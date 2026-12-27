package PerlMsvc::Build::ReadLine;

use strict;
use warnings;

use Carp                  qw(croak);
use Cwd                   qw(abs_path);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use PerlMsvc::Build::Util qw(capture copy_tree run_in write_file);

use Exporter qw(import);
our @EXPORT_OK = qw(build_and_stage);

my $PINNED_COMMIT = 'de8e722b107b086f90af26673884d13f6d12ccc0';
my $REPOSITORY
    = 'https://github.com/itsuki-hayashi/perl-term-readline-gnu-win';

sub build_and_stage {
    my (%arg) = @_;
    for my $key (qw(root out stage target_perl)) {
        croak "Missing $key for Readline build"
            unless defined $arg{$key} && length $arg{$key};
    }
    my $run = $arg{run} // \&run_in;
    croak 'run must be a code reference' unless ref $run eq 'CODE';

    my $source = File::Spec->catdir( $arg{root}, 'upstream',
        'term-readline-gnu-win' );
    my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
    croak "Readline submodule is missing: $source" unless -f $makefile;
    local $ENV{GIT_CONFIG_COUNT} = 0;
    my $revision = capture( 'git', '-C', $source, 'rev-parse', 'HEAD' );
    chomp $revision;
    croak "Readline submodule is at $revision, expected $PINNED_COMMIT"
        unless $revision eq $PINNED_COMMIT;

    my $work
        = File::Spec->catdir( $arg{out}, 'work', 'term-readline-gnu-win' );
    _remove_owned_tree( $work, $arg{out} );
    copy_tree( $source, $work );

    my $perl = $arg{target_perl};
    local $ENV{PATH} = dirname($perl) . ';' . ( $ENV{PATH} // q{} );
    $run->( $work, $perl, 'Makefile.PL', 'INSTALLDIRS=site' );
    $run->( $work, 'nmake', '/nologo' );
    if ( $arg{test} ) {
        _prepare_test_launcher( $perl, $work );
        $run->( $work, 'nmake', '/nologo', 'test' );
    }
    $run->( $work, 'nmake', '/nologo', 'install' );

    my $xs = File::Spec->catfile( $arg{stage}, 'site', 'lib', 'auto',
        'Term', 'ReadLine', 'Gnu', 'Gnu.dll' );
    croak "Readline XS DLL was not installed: $xs" unless -s $xs;
    _stage_licenses( $source, $arg{stage} );
    _remove_install_metadata( $arg{stage} );
    _check_relocatable_files( $source, $work, $arg{stage} );
    $run->(
        $arg{stage}, $perl, '-MTerm::ReadLine', '-e',
        'my $term = Term::ReadLine->new(q(Perl MSVC)); die q(GNU backend unavailable) unless $term->ReadLine eq q(Term::ReadLine::Gnu)'
    );
    return;
}

sub _remove_install_metadata {
    my ($stage) = @_;
    my @files = (
        File::Spec->catfile(
            $stage, 'site',     'lib', 'auto',
            'Term', 'ReadLine', 'Gnu', '.packlist'
        ),
        File::Spec->catfile( $stage, 'lib', 'perllocal.pod' )
    );
    for my $file (@files) {
        next unless -f $file;
        chmod 0644, $file or croak "Cannot make $file writable: $!";
        unlink $file or croak "Cannot remove $file: $!";
    }
    return;
}

sub _check_relocatable_files {
    my ( $source, $work, $stage ) = @_;
    my @files = (
        File::Spec->catfile( $stage, 'bin', 'perlsh' ),
        File::Spec->catfile( $stage, 'bin', 'perlsh.bat' ),
        File::Spec->catfile(
            $stage, 'site', 'lib', 'Term', 'ReadLine', 'Gnu.pm'
        ),
        File::Spec->catfile(
            $stage, 'site', 'lib', 'Term', 'ReadLine', 'Gnu', 'XS.pm'
        )
    );
    for my $file (@files) {
        open my $fh, '<:raw', $file or croak "Cannot read $file: $!";
        local $/ = undef;
        my $body = <$fh>;
        close $fh or croak "Cannot close $file: $!";
        $body =~ tr{\\}{/};
        for my $path ( $source, $work, $stage ) {
            my $normalized = $path;
            $normalized =~ tr{\\}{/};
            croak "Build path remains in $file"
                if index( lc($body), lc($normalized) ) >= 0;
        }
    }
    my $launcher = $files[1];
    open my $fh, '<:raw', $launcher
        or croak "Cannot read $launcher: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $launcher: $!";
    croak
        "Readline launcher does not locate Perl relative to itself: $launcher"
        unless $body =~ /%~dp0perl\.exe/ix;
    return;
}

sub _prepare_test_launcher {
    my ( $perl, $work ) = @_;
    my $source_bin = dirname($perl);
    my $test_bin   = File::Spec->catdir( $work, 'bin' );
    make_path($test_bin);

    # The portable PL2Bat launcher in blib/script finds ../../bin/perl.exe.
    # Supply that layout in the disposable build tree for the fork's tests.
    my $test_perl = File::Spec->catfile( $test_bin, 'perl.exe' );
    copy( $perl, $test_perl )
        or croak "Cannot copy $perl to $test_perl: $!";
    my $target_lib = File::Spec->catdir( $source_bin, '..', 'lib' );
    copy_tree( $target_lib, File::Spec->catdir( $work, 'lib' ) );
    opendir my $dh, $source_bin
        or croak "Cannot list $source_bin: $!";
    my @dlls = grep {
        /\Aperl\d+\.dll\z/ix && -f File::Spec->catfile( $source_bin, $_ )
    } readdir $dh;
    closedir $dh or croak "Cannot close $source_bin: $!";
    croak "Cannot find Perl runtime DLL in $source_bin" unless @dlls;
    for my $name (@dlls) {
        my $from = File::Spec->catfile( $source_bin, $name );
        my $to   = File::Spec->catfile( $test_bin,   $name );
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
    }
    return;
}

sub _remove_owned_tree {
    my ( $tree, $out ) = @_;
    return unless -d $tree;
    my $out_path  = abs_path($out);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve Readline work directory: $tree"
        unless defined $out_path && defined $tree_path;
    $out_path  =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    croak "Refusing to remove path outside output directory: $tree"
        unless index( lc $tree_path, lc( $out_path . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

sub _stage_licenses {
    my ( $source, $stage ) = @_;
    my $dest
        = File::Spec->catdir( $stage, 'licenses', 'Term-ReadLine-Gnu-win' );
    make_path($dest);
    for my $name (qw(LICENSE COPYING THIRD_PARTY_NOTICES.md)) {
        my $from = File::Spec->catfile( $source, $name );
        my $to   = File::Spec->catfile( $dest,   $name );
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
    }
    copy_tree(
        File::Spec->catdir( $source, 'LICENSES' ),
        File::Spec->catdir( $dest,   'LICENSES' )
    );
    my $manifest = File::Spec->catfile( $source, 'vendor', 'manifest.json' );
    my $manifest_copy = File::Spec->catfile( $dest, 'vendor-manifest.json' );
    copy( $manifest, $manifest_copy )
        or croak "Cannot copy $manifest to $manifest_copy: $!";
    write_file(
        File::Spec->catfile( $dest, 'SOURCE.txt' ),
        "$REPOSITORY\nGit commit: $PINNED_COMMIT\n"
    );
    return;
}

1;
