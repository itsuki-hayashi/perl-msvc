#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use Carp           qw(croak);
use Cwd            qw(abs_path getcwd);
use Digest::SHA    qw(sha256_hex);
use File::Basename qw(dirname);
use File::Compare  qw(compare);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path remove_tree);
use File::Spec;
use Getopt::Long          qw(GetOptions);
use IO::Compress::Zip     qw($ZipError);
use IO::Uncompress::Unzip qw($UnzipError);
use Win32                 ();

my $root = dirname( abs_path(__FILE__) );
my ( $target, $arch, $test, $help ) = ( 'portable', 'x64', 0, 0 );
my $source = File::Spec->catdir( $root, 'upstream', 'perl' );
my $out    = File::Spec->catdir( $root, 'out' );
my $work   = File::Spec->catdir( $out, 'work',  'perl-portable' );
my $stage  = File::Spec->catdir( $out, 'stage', 'perl-msvc-5.44.0-x64' );
my $zip    = File::Spec->catfile( $out, 'perl-msvc-5.44.0-x64.zip' );

main();

sub main {
    parse_options();
    if ( $target eq 'msi' ) {
        build_msi();
        return;
    }
    my $cctype = validate_environment();
    make_path($out);
    build_core($cctype) if $target eq 'core' || $target eq 'portable';
    if ( $target eq 'package' ) {
        patch_config($stage);
        package_metadata( $source, $stage );
    }
    my $exe = File::Spec->catfile( $stage, 'bin', 'perl.exe' );
    die "Install did not produce $exe\n" unless -f $exe;
    run_in( $stage, $exe, '-e',
        'use Config; use DynaLoader; print qq(Perl $] installed\n)' );
    verify_relocation( $stage, $out );
    if ( $target eq 'portable' || $target eq 'package' ) {
        package_archive();
    }
    elsif ( $target eq 'core' ) {
        print "Stage: $stage\n";
    }
    return;
}

sub parse_options {
    GetOptions(
        'target=s' => \$target,
        'arch=s'   => \$arch,
        'test!'    => \$test,
        'help'     => \$help
    ) or usage();
    usage() if $help;
    die "Only x64 is supported\n" unless $arch eq 'x64';
    die "Supported targets: core, portable, verify, package, msi\n"
        unless $target eq 'core'
        || $target eq 'portable'
        || $target eq 'verify'
        || $target eq 'package'
        || $target eq 'msi';
    die "This build requires Windows\n" unless $^O eq 'MSWin32';
    return;
}

sub validate_environment {
    die "Perl submodule is missing\n"
        unless -f File::Spec->catfile( $source, 'win32', 'Makefile' );
    my $pinned   = 'e634cc838fb1785dfafb5d13b52807ea16b5c52c';
    my $revision = capture( 'git', '-C', $source, 'rev-parse', 'HEAD' );
    chomp $revision;
    die "Perl submodule is at $revision, expected $pinned\n"
        unless $revision eq $pinned;
    for my $command (qw(cl nmake link)) {
        my $found = system( 'cmd', '/d', '/c', "where $command >nul 2>nul" );
        die
            "$command is unavailable; run from an x64 Visual Studio Developer Command Prompt\n"
            if $found != 0;
    }
    die "Use an x64 MSVC Developer Command Prompt\n"
        unless ( $ENV{VSCMD_ARG_TGT_ARCH} // '' ) eq 'x64'
        || ( $ENV{Platform} // '' ) eq 'x64';
    my ($vs_major)
        = (
        ( $ENV{VSCMD_VER} // $ENV{VisualStudioVersion} // '' ) =~ /^(\d+)/x );
    my %cctype = (
        14 => 'MSVC140',
        15 => 'MSVC141',
        16 => 'MSVC142',
        17 => 'MSVC143',
        18 => 'MSVC145'
    );
    die "Unsupported or unknown Visual Studio toolset\n"
        unless $vs_major && $cctype{$vs_major};
    return $cctype{$vs_major};
}

sub build_core {
    my ($cctype) = @_;
    remove_tree($work)  if -d $work;
    remove_tree($stage) if -d $stage;
    copy_tree( $source, $work );
    prepare_portable_sources($work);
    make_path($stage);
    my @make = (
        'nmake',          '/nologo',
        '/f',             'Makefile',
        "CCTYPE=$cctype", "INST_TOP=$stage",
        'INST_VER=',      'INST_ARCH=',
        'USE_NO_REGISTRY=define'
    );
    run_in( File::Spec->catdir( $work, 'win32' ), @make, 'all' );
    run_in( File::Spec->catdir( $work, 'win32' ),
        @make, ( -t STDIN ? 'test' : 'test-notty' ) )
        if $test;
    run_in( File::Spec->catdir( $work, 'win32' ), @make, 'installbare' );
    patch_config($stage);
    package_metadata( $source, $stage );
    return;
}

sub package_archive {
    create_zip( $stage, $zip );
    verify_zip( $zip, $out );
    open my $fh, '<:raw', $zip or croak "Cannot read $zip: $!";
    my $sha = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh;
    print "ZIP: $zip\nSHA-256: $sha\n";
    return;
}

sub build_msi {
    my $perl = File::Spec->catfile( $stage, 'bin', 'perl.exe' );
    die "Build Perl core before the MSI: missing $perl\n" unless -f $perl;
    my $wix = $ENV{WIX_EXE}
        // 'C:\\Program Files\\WiX Toolset v7.0\\bin\\wix.exe';
    die "WiX v7 is unavailable: $wix\n" unless -f $wix;
    my $installer = File::Spec->catdir( $out, 'installer' );
    make_path($installer);
    my $license = File::Spec->catfile( $installer, 'Perl-license.rtf' );
    write_license_rtf($license);
    my $source_file
        = File::Spec->catfile( $root, 'installer', 'wix', 'PerlMsvc.wxs' );
    my $msi = File::Spec->catfile( $out, 'perl-msvc-5.44.0-x64.msi' );
    my $candidate
        = File::Spec->catfile( $installer, "perl-msvc-5.44.0-x64-$$.msi" );
    run_in(
        $root,                  $wix,
        'build',                '-arch',
        'x64',                  '-culture',
        'en-US',                '-ext',
        'WixToolset.UI.wixext', '-d',
        "Stage=$stage",         '-d',
        "LicenseRtf=$license",  '-pdbtype',
        'none',                 '-o',
        $candidate,             $source_file
    );
    run_in( $root, $wix, 'msi', 'validate', $candidate );
    my $previous = "$msi.previous";

    if ( -f $previous ) {
        unlink $previous or croak "Cannot remove $previous: $!";
    }
    if ( -f $msi ) {
        rename $msi, $previous or croak "Cannot preserve $msi: $!";
    }
    unless ( rename $candidate, $msi ) {
        my $error = $!;
        rename $previous, $msi if -f $previous;
        croak "Cannot publish $msi: $error";
    }
    if ( -f $previous ) {
        unlink $previous or croak "Cannot remove $previous: $!";
    }
    print "MSI: $msi\n";
    return;
}

sub write_license_rtf {
    my ($path) = @_;
    my $rtf
        = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Courier New;}}\\f0\\fs18\n";
    for my $name (qw(Artistic Copying)) {
        my $file = File::Spec->catfile( $stage, $name );
        open my $fh, '<:raw', $file or croak "Cannot read $file: $!";
        local $/ = undef;
        my $body = <$fh>;
        close $fh or croak "Cannot close $file: $!";
        $body =~ s/([^\x09\x0A\x0D\x20-\x7E])/?/gx;
        $body =~ s/([\\{}])/\\$1/gx;
        $body =~ s/\r?\n/\\par\n/gx;
        $rtf .= "$name\\par\n$body\\par\\par\n";
    }
    write_file( $path, $rtf . "}\n" );
    return;
}

sub usage {
    print
        "Usage: perl build.pl [--target core|portable|verify|package|msi] [--arch x64] [--test]\n";
    exit 0;
}

sub run_in {
    my ( $dir, @cmd ) = @_;
    my $before = getcwd();
    chdir $dir or croak "Cannot enter $dir: $!";
    print '+ ', join( ' ', @cmd ), "\n";
    my $status = system { $cmd[0] } @cmd;
    chdir $before or croak "Cannot return to $before: $!";
    die "Command failed (exit " . ( $status >> 8 ) . "): @cmd\n"
        if $status != 0;
    return;
}

sub capture {
    my @cmd = @_;
    open my $fh, '-|', @cmd or croak "Cannot run @cmd: $!";
    local $/ = undef;
    my $output = <$fh>;
    close $fh or croak "Command failed: @cmd\n";
    return $output;
}

sub copy_tree {
    my ( $from, $to ) = @_;
    make_path($to);
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $path = $File::Find::name;
                my $rel  = File::Spec->abs2rel( $path, $from );
                return if $rel eq '.';
                if ( $rel =~ /(?:^|[\\\/])\.git(?:[\\\/]|$)/x ) {
                    $File::Find::prune = 1 if -d $path;
                    return;
                }
                my $dest = File::Spec->catfile( $to, $rel );
                if ( -d $path ) { make_path($dest); return; }
                make_path( dirname($dest) );
                return if -f $dest && compare( $path, $dest ) == 0;
                copy( $path, $dest )
                    or croak "Cannot copy $path to $dest: $!";
                my @stat = stat($path);
                utime( $stat[8], $stat[9], $dest );
            }
        },
        $from
    );
    return;
}

sub replace_once {
    my ( $file, $old, $new ) = @_;
    open my $in, '<:raw', $file or croak "Cannot read $file: $!";
    local $/ = undef;
    my $body = <$in>;
    close $in;
    return if index( $body, $new ) >= 0;
    my $count = ( $body =~ s/\Q$old\E/$new/gx );
    die "Expected one source pattern in $file, found $count\n"
        unless $count == 1;
    chmod 0644, $file or croak "Cannot make $file writable: $!";
    write_file( $file, $body );
    return;
}

sub prepare_portable_sources {
    my ($tree) = @_;
    my $pl2bat = File::Spec->catfile( $tree, 'cpan', 'ExtUtils-PL2Bat',
        'lib', 'ExtUtils', 'PL2Bat.pm' );

    # Portable::Dist chooses Perl next to the launcher, then in ../../bin.
    # Change the generator before NMAKE creates the core batch files; the
    # installed module will also generate portable CPAN launchers later.
    replace_once(
        $pl2bat,
        '\@perl $opts{otherargs}',
        '\@if exist "%~dp0perl.exe" ("%~dp0perl.exe" $opts{otherargs}) else ("%~dp0..\\\\..\\\\bin\\\\perl.exe" $opts{otherargs})'
    );
    replace_once(
        $pl2bat,
        '\@perl $opts{ntargs}',
        '\@if exist "%~dp0perl.exe" ("%~dp0perl.exe" $opts{ntargs}) else ("%~dp0..\\\\..\\\\bin\\\\perl.exe" $opts{ntargs})'
    );
    my $runperl = File::Spec->catfile( $tree, 'win32', 'bin', 'runperl.pl' );
    replace_once(
        $runperl,
        'exec "perl", "-x", $0, @ARGV;',
        'exec $^X, "-x", $0, @ARGV;'
    );
    my $perlivp = File::Spec->catfile( $tree, 'utils', 'perlivp.PL' );
    replace_once(
        $perlivp,
        q{my \$perlpath = '$perlpath';},
        q{my \$perlpath = \$^X;}
    );
    replace_once(
        $perlivp,
        'my $perl_V = qx($perlpath -V);',
        'my $perl_V = qx("$perlpath" -V);'
    );
    replace_once(
        $perlivp,
        q{@INC = grep { length && $_ ne '.' } split ' ', $perl_V;},
        q{@INC = grep { length && $_ ne '.' } map { s/^\s+|\s+$//gr } split /\n/, $perl_V;}
    );

    # Core utilities and podlators both generate shell fallbacks from .PL.
    # Keep those fallbacks generic so no build directory enters a batch file.
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $file = $File::Find::name;
                return unless -f $file && $file =~ /\.PL\z/x;
                open my $in, '<:raw', $file or croak "Cannot read $file: $!";
                local $/ = undef;
                my $body = <$in>;
                close $in;
                my $count = $body
                    =~ s/exec[ ]\$Config\{(?:perlpath|'perlpath')\}[ ]-S/exec perl -S/gx;
                return unless $count;
                chmod 0644, $file or croak "Cannot make $file writable: $!";
                write_file( $file, $body );
            }
        },
        $tree
    );
    return;
}

sub create_zip {
    my ( $from, $file ) = @_;
    my @files;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                push @files, $File::Find::name if -f $File::Find::name;
            }
        },
        $from
    );
    @files = sort @files;
    die "Nothing to package\n" unless @files;
    my $zipper;
    for my $path (@files) {
        my $name = File::Spec->abs2rel( $path, dirname($from) );
        $name =~ tr|\\|/|;
        if ( !$zipper ) {
            $zipper = IO::Compress::Zip->new( $file, Name => $name )
                or croak "Cannot create ZIP: $ZipError\n";
        }
        else {
            $zipper->newStream( Name => $name )
                or croak "Cannot add $name: $ZipError\n";
        }
        open my $input, '<:raw', $path or croak "Cannot read $path: $!";
        my $buffer;
        while ( read( $input, $buffer, 65536 ) ) {
            $zipper->print($buffer)
                or croak "Cannot write $name: $ZipError\n";
        }
        close $input;
    }
    $zipper->close or croak "Cannot finish ZIP: $ZipError\n";
    return;
}

sub patch_config {
    my ($prefix) = @_;
    my $file = File::Spec->catfile( $prefix, 'lib', 'Config.pm' );
    open my $in, '<:raw', $file or croak "Cannot read $file: $!";
    local $/ = undef;
    my $body = <$in>;
    close $in;
    if ( $body !~ /perl-msvc[ ]relocatable[ ]Config/x ) {
        my $hex = unpack( 'H*', $prefix );
        my $old
            = 'return exists $self->{$key} ? $self->{$key} : $self->fetch_string($key);';
        my $new
            = 'my $value = exists $self->{$key} ? $self->{$key} : $self->fetch_string($key);'
            . "\n    return _perl_msvc_relocate(\$value);";
        my $count = ( $body =~ s/\Q$old\E/$new/x );
        die "Cannot patch Config::FETCH in $file\n" unless $count == 1;
        my $helper = <<"END_HELPER";
# perl-msvc relocatable Config
sub _perl_msvc_relocate {
    my (\$value) = \@_;
    return \$value unless defined \$value;
    my \$built_prefix = pack('H*', '$hex');
    my \$current_prefix = \$^X;
    \$current_prefix =~ s{[\\\\/]bin[\\\\/][^\\\\/]+\$}{}i;
    \$value =~ s/\\Q\$built_prefix\\E/\$current_prefix/ig;
    return \$value;
}

END_HELPER
        $body =~ s/\nsub[ ]FETCH[ ]\{/\n$helper\nsub FETCH {/x
            or croak "Cannot insert Config helper\n";
        chmod 0644, $file or croak "Cannot make $file writable: $!";
        write_file( $file, $body );
    }
    my $heavy = File::Spec->catfile( $prefix, 'lib', 'Config_heavy.pl' );
    open my $heavy_in, '<:raw', $heavy or croak "Cannot read $heavy: $!";
    my $heavy_body = <$heavy_in>;
    close $heavy_in;
    if ( $heavy_body !~ /perl-msvc[ ]relocatable[ ]config_sh/x ) {
        my $old_sh = 'substr $Config_SH_expanded, 1, $config_sh_len;';
        my $new_sh
            = '# perl-msvc relocatable config_sh'
            . "\n    "
            . 'Config::_perl_msvc_relocate(substr $Config_SH_expanded, 1, $config_sh_len);';
        my $count = ( $heavy_body =~ s/\Q$old_sh\E/$new_sh/x );
        die "Cannot patch config_sh in $heavy\n" unless $count == 1;
        $heavy_body
            =~ s/return[ ]map[ ]\{[ ]chomp;[ ]\$_[ ]\}[ ]grep/return map { chomp; Config::_perl_msvc_relocate(\$_) } grep/x
            or croak "Cannot patch config_re in $heavy\n";
        chmod 0644, $heavy or croak "Cannot make $heavy writable: $!";
        write_file( $heavy, $heavy_body );
    }
    return;
}

sub package_metadata {
    my ( $from, $prefix ) = @_;
    for my $name (qw(Artistic Copying README.win32)) {
        my $origin = File::Spec->catfile( $from,   $name );
        my $dest   = File::Spec->catfile( $prefix, $name );
        copy( $origin, $dest ) or croak "Cannot package $name: $!";
    }
    write_file( File::Spec->catfile( $prefix, 'README-perl-msvc.txt' ),
        <<'README' );
Perl MSVC portable ZIP (Perl 5.44.0, x64)

Extract this directory anywhere on Windows and run bin\perl.exe directly.
The Microsoft Visual C++ Redistributable compatible with the build toolset is
required on the target computer. Building XS modules requires an x64 MSVC
Developer Command Prompt. CPAN modules install into this extracted tree.

Perl source: https://github.com/Perl/perl5 tag v5.44.0
README
    return;
}

sub verify_relocation {
    my ( $prefix, $output ) = @_;
    my $verify = File::Spec->catdir( $output, 'verify' );
    make_path($verify);
    my $unicode_path = File::Spec->catdir( $verify, "Moved Perl Ω $$" );
    Win32::CreateDirectory($unicode_path)
        or croak "Cannot create Unicode test directory: "
        . Win32::GetLastError() . "\n";
    my $moved = Win32::GetANSIPathName($unicode_path);
    die "Cannot access Unicode test directory\n" unless $moved && -d $moved;
    copy_tree( $prefix, $moved );
    my $perl = File::Spec->catfile( $moved, 'bin', 'perl.exe' );
    local $ENV{PERL5LIB}             = undef;
    local $ENV{PERLLIB}              = undef;
    local $ENV{PERL_LOCAL_LIB_ROOT}  = undef;
    local $ENV{PERL_MM_OPT}          = undef;
    local $ENV{PERL_MB_OPT}          = undef;
    local $ENV{PERL_MSVC_BUILD_ROOT} = $prefix;
    my $check
        = q{use Config; use Cwd; use List::Util; use DynaLoader; }
        . q{die "bad version" unless $] >= 5.044; }
        . q{die "old path in Config" if grep { defined($_) && index(lc($_), lc($ENV{PERL_MSVC_BUILD_ROOT})) >= 0 } values %Config; }
        . q{die "old path in INC" if grep { index(lc($_), lc($ENV{PERL_MSVC_BUILD_ROOT})) >= 0 } @INC; }
        . q{die "bad install root" unless index(lc($Config{installprefix}), lc($^X)) == 0 || -d $Config{installprefix};};
    my $check_script = File::Spec->catfile( $verify, "runtime-check-$$.pl" );
    write_file( $check_script, $check . "\n" );
    run_in( $output, $perl, $check_script );
    test_xs( $perl, $output, "moved-$$" );

    my $moved_again
        = File::Spec->catdir( $output, 'verify', "Moved again $$" );
    copy_tree( $moved, $moved_again );
    my $perl_again = File::Spec->catfile( $moved_again, 'bin', 'perl.exe' );
    run_in( $output, $perl_again, '-MRelocProbe', '-e',
        'die unless RelocProbe::answer() == 42' );
    return;
}

sub test_xs {
    my ( $perl, $output, $tag ) = @_;
    my $fixture = File::Spec->catdir( $output, 'verify', "xs-fixture-$tag" );
    make_path( File::Spec->catdir( $fixture, 'lib' ) );
    write_file(
        File::Spec->catfile( $fixture, 'Makefile.PL' ),
        "use ExtUtils::MakeMaker; WriteMakefile(NAME => 'RelocProbe', VERSION => '0.01');\n"
    );
    write_file(
        File::Spec->catfile( $fixture, 'lib', 'RelocProbe.pm' ),
        "package RelocProbe; our \$VERSION = '0.01'; require XSLoader; XSLoader::load('RelocProbe', \$VERSION); 1;\n"
    );
    write_file(
        File::Spec->catfile( $fixture, 'RelocProbe.xs' ),
        "#include \"EXTERN.h\"\n#include \"perl.h\"\n#include \"XSUB.h\"\nMODULE = RelocProbe PACKAGE = RelocProbe\nint\nanswer()\nCODE:\n  RETVAL = 42;\nOUTPUT:\n  RETVAL\n"
    );
    run_in( $fixture, $perl,   'Makefile.PL', 'INSTALLDIRS=site' );
    run_in( $fixture, 'nmake', '/nologo' );
    run_in( $fixture, 'nmake', '/nologo', 'install' );
    run_in( $output, $perl, '-MRelocProbe', '-e',
        'die unless RelocProbe::answer() == 42' );
    return;
}

sub write_file {
    my ( $path, $content ) = @_;
    open my $fh, '>:raw', $path or croak "Cannot write $path: $!";
    print {$fh} $content;
    close $fh or croak "Cannot close $path: $!";
    return;
}

sub verify_zip {
    my ( $archive, $output ) = @_;
    my $dest = File::Spec->catdir( $output, 'verify', "Extracted ZIP $$" );
    make_path($dest);
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open ZIP: $UnzipError\n";
    for ( ;; ) {
        my $name = $reader->getHeaderInfo->{Name};
        die "Unsafe ZIP entry $name\n"
            if $name =~ m{(?:^/|^\\|^[A-Za-z]:|(?:^|/)\.\.(?:/|$))}x;
        my @parts = split m{/}x, $name;
        my $path  = File::Spec->catfile( $dest, @parts );
        make_path( dirname($path) );
        open my $fh, '>:raw', $path or croak "Cannot extract $path: $!";
        my $data;
        while ( my $size = $reader->read($data) ) {
            die "ZIP read error: $UnzipError\n" if $size < 0;
            print {$fh} $data;
        }
        close $fh;
        last unless $reader->nextStream();
    }
    my $perl = File::Spec->catfile( $dest, 'perl-msvc-5.44.0-x64', 'bin',
        'perl.exe' );
    run_in( $output, $perl, '-e',
        'use Config; use Cwd; die unless -d $Config{installprefix}' );
    verify_launchers( File::Spec->catdir( $dest, 'perl-msvc-5.44.0-x64' ),
        $output );
    test_xs( $perl, $output, "zip-$$" );
    return;
}

sub verify_launchers {
    my ( $prefix, $output ) = @_;
    my $bin  = File::Spec->catdir( $prefix, 'bin' );
    my $perl = File::Spec->catfile( $bin, 'perl.exe' );
    my $built
        = File::Spec->catdir( $output, 'stage', 'perl-msvc-5.44.0-x64' );
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $file = $File::Find::name;
                return unless -f $file && $file =~ /\.bat\z/ix;
                open my $in, '<:raw', $file or croak "Cannot read $file: $!";
                local $/ = undef;
                my $body = <$in>;
                close $in;
                die "Build path remains in $file\n"
                    if index( lc($body), lc($built) ) >= 0;
            }
        },
        $bin
    );
    local $ENV{PATH}
        = File::Spec->catdir( $ENV{SystemRoot} || 'C:\\Windows', 'System32' );
    run_in( $output, File::Spec->catfile( $bin, 'prove.bat' ), '--version' );
    run_in( $output, File::Spec->catfile( $bin, 'perlivp.bat' ), '-p' );
    my $sitebin = File::Spec->catdir( $prefix, 'site', 'bin' );
    make_path($sitebin);
    my $script = File::Spec->catfile( $sitebin, 'portable-probe.pl' );
    my $batch  = File::Spec->catfile( $sitebin, 'portable-probe.bat' );
    write_file( $script, "#!perl\nprint qq(portable launcher ok\\n);\n" );
    run_in( $output, $perl, '-MExtUtils::PL2Bat', '-e',
        'ExtUtils::PL2Bat::pl2bat(in => shift, out => shift)',
        $script, $batch );
    run_in( $output, $batch );
    return;
}
