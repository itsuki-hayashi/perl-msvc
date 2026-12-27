package PerlMsvc::Build::Core;
use strict;
use warnings;
use Carp           qw(croak);
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path remove_tree);
use File::Spec;
use Exporter              qw(import);
use PerlMsvc::Build::Util qw(run_in copy_tree replace_once write_file);
our @EXPORT_OK = qw(build_core patch_config package_metadata);

sub build_core {
    my (%arg)  = @_;
    my $cctype = $arg{cctype};
    my $source = $arg{source};
    my $out    = $arg{out};
    my $work   = $arg{work};
    my $stage  = $arg{stage};
    my $test   = $arg{test};
    _remove_owned_tree( $work,  $out );
    _remove_owned_tree( $stage, $out );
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

sub _remove_owned_tree {
    my ( $tree, $out ) = @_;
    return unless -d $tree;
    my $out_path  = abs_path($out);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve removal target: $tree"
        unless defined $out_path && defined $tree_path;
    $out_path  =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    croak "Refusing to remove path outside output directory: $tree"
        unless index( lc $tree_path, lc( $out_path . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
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
    replace_once(
        $pl2bat,
        'my $start = $Config{startperl};',
        "my \$start = '#!perl';"
    );
    replace_once(
        $pl2bat,
        'if ( not $linedone and $line =~ /^#!.*perl/ ) {',
        'if ( not $linedone and $line =~ /^#!.*perl/i ) {'
            . "\n\t\t\t"
            . '$line =~ s{^#!.*?perl(?:\.exe)?(?=\s|\z)}{#!perl}i;'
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

Extract this directory anywhere on Windows 11 or Windows Server 2025 (or
newer) and run bin\perl.exe directly.
The Microsoft Visual C++ Redistributable compatible with the build toolset is
required on the target computer. Building XS modules requires an x64 MSVC
Developer Command Prompt. CPAN modules install into this extracted tree.
This package includes LWP and HTTPS support; Perl::Tidy and Perl::Critic;
DBIx::Class, Moose, Template::Toolkit, App::Ack, App::cpanminus, Dist::Zilla,
Carton, DBD::SQLite, DBD::Pg, DBD::mysql, YAML, Log::Log4perl,
Term::ReadLine::Gnu, Term::ReadKey, Test::Simple, Devel::NYTProf 6.16,
Test::Differences (with Algorithm::Diff and Text::Diff), AnyEvent,
Dancer2, Type::Tiny, Test2::Suite, Mojolicious, Plack, CHI, Redis,
Email::Sender, JSON::XS, Minion, Rex, POE, PDL, Catalyst, Getopt::Long,
IO::Async, Future, and FFI::Platypus; and their locked dependencies.
Starman is not included because it does not support native Windows.
OpenSSL 3.5.10, PostgreSQL and MySQL client libraries, libffi 3.8.3, and
Expat 2.11.0 have runtime DLLs private to their XS consumers. They are not
added to bin or the system PATH. Devel::NYTProf links pinned official zlib
1.4 as a static MSVC /MD library; no zlib DLL is added to bin or PATH.
The native source pin is in native-lock.json; zlib's LICENSE is bundled.
Database servers and native development files are not included. Perl
development files support building compatible XS modules.
PDL XS extensions additionally need Visual Studio's x64 clang-cl, the
site\lib\PDL\Core\pdl-msvc-complex.h compatibility header forced into the
compile, and clang_rt.builtins-x86_64.lib on the link line.
Windows Event Log integration through Sys::Syslog is not bundled.

Perl source: https://github.com/Perl/perl5 tag v5.44.0
OpenSSL source: https://github.com/openssl/openssl tag openssl-3.5.10
README
    return;
}
1;
