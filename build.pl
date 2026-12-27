#!/usr/bin/env perl
use strict;
use warnings;
use Carp    qw(croak);
use English qw(-no_match_vars);
sub MINIMUM_TOOLSET_MINOR () { return 50; }
sub TOOLCHAIN_VERSION_14 ()  { return 14; }
sub TOOLCHAIN_VERSION_15 ()  { return 15; }
sub TOOLCHAIN_VERSION_16 ()  { return 16; }
sub TOOLCHAIN_VERSION_17 ()  { return 17; }
sub TOOLCHAIN_VERSION_18 ()  { return 18; }
sub DOLLAR_SIGN ()           { return q{$}; }
sub BACKSLASH ()             { return q{\\}; }
our $VERSION = '0.1.0';
use utf8;
use FindBin ();
use lib "$FindBin::Bin/lib";
use File::Path qw(make_path);
use File::Spec;
use Getopt::Long             qw(GetOptions);
use PerlMsvc::Build::Core    qw(build_core patch_config package_metadata);
use PerlMsvc::Build::Package qw(build_msi package_archive);
use PerlMsvc::Build::Util    qw(capture run_in);
use PerlMsvc::Build::Verify  qw(verify_stage verify_relocation verify_zip);

my $root   = $FindBin::Bin;
my $source = File::Spec->catdir( $root, 'upstream', 'perl' );
my $out    = File::Spec->catdir( $root, 'out' );
my $work   = File::Spec->catdir( $out,  'work',  'perl-portable' );
my $stage  = File::Spec->catdir( $out,  'stage', 'perl-msvc-5.44.0-x64' );
my $zip    = File::Spec->catfile( $out, 'perl-msvc-5.44.0-x64.zip' );
my ( $target, $arch, $test, $help, $resume )
    = ( 'portable', 'x64', 0, 0, undef );

main();

sub main {
    parse_options();
    my @locale_keys = grep {/\A(?:LANG|LC_)/xms} keys %ENV;
    local @ENV{@locale_keys} = @ENV{@locale_keys};
    delete @ENV{@locale_keys};
    if ( $target eq 'msi' ) {
        verify_stage( $stage, $out );
        build_msi( $root, $out, $stage );
        return;
    }

    my $cctype = validate_environment();
    make_path($out);
    if ( $target eq 'core' || $target eq 'portable' ) {
        build_core(
            root   => $root,
            cctype => $cctype,
            source => $source,
            out    => $out,
            work   => $work,
            stage  => $stage,
            test   => $test,
        );
        build_bundled_modules();
    }
    elsif ( $target eq 'modules' ) {
        build_bundled_modules(1);
    }
    elsif ( $target eq 'package' ) {
        patch_config($stage);
        package_metadata( root => $root, source => $source, stage => $stage );
    }

    my $exe = File::Spec->catfile( $stage, 'bin', 'perl.exe' );
    if ( !( -f $exe ) ) {
        die "Install did not produce $exe\n";
    }
    run_in( $stage, $exe, '-e',
              q{use Config; use DynaLoader; print qq(Perl }
            . DOLLAR_SIGN
            . q{] installed}
            . BACKSLASH
            . q{n)} );
    verify_stage( $stage, $out );
    verify_relocation( $stage, $out );
    if ( $target eq 'portable' || $target eq 'package' ) {
        package_archive( $stage, $zip );
        verify_zip( $zip, $out );
    }
    elsif ( $target eq 'core' || $target eq 'modules' ) {
        print "Stage: $stage\n" or croak 'Cannot print: ' . $OS_ERROR;
    }
    return;
}

sub build_bundled_modules {
    my ($reuse_openssl) = @ARG;
    require PerlMsvc::Build::OpenSSL;
    require PerlMsvc::Build::Database;
    require PerlMsvc::Build::Expat;
    require PerlMsvc::Build::FFI;
    require PerlMsvc::Build::Zlib;
    require PerlMsvc::Build::CPAN;
    require PerlMsvc::Build::ReadLine;
    my $openssl_prefix
        = File::Spec->catdir( $out, 'work', 'openssl-install' );

    if ($reuse_openssl) {
        my $crypto = File::Spec->catfile( $openssl_prefix, 'bin',
            'libcrypto-3-x64.dll' );
        if ( !( -f $crypto ) ) {
            die "Build OpenSSL before resuming modules: missing $crypto\n";
        }
    }
    if ( !($reuse_openssl) ) {
        $openssl_prefix = PerlMsvc::Build::OpenSSL::build_and_stage(
            root      => $root,
            out       => $out,
            stage     => $stage,
            host_perl => $EXECUTABLE_NAME,
            test      => $test,
            run       => \&run_in,
        );
    }
    my $perl            = File::Spec->catfile( $stage, 'bin', 'perl.exe' );
    my $client_prefixes = PerlMsvc::Build::Database::prepare_clients(
        root           => $root,
        out            => $out,
        stage          => $stage,
        openssl_prefix => $openssl_prefix,
        run            => \&run_in,
    );
    $client_prefixes->{expat} = PerlMsvc::Build::Expat::prepare_expat(
        root  => $root,
        out   => $out,
        stage => $stage,
        run   => \&run_in,
    );
    $client_prefixes->{libffi} = PerlMsvc::Build::FFI::prepare_libffi(
        root  => $root,
        out   => $out,
        stage => $stage,
        run   => \&run_in,
    );
    $client_prefixes->{zlib} = PerlMsvc::Build::Zlib::prepare_zlib(
        root  => $root,
        out   => $out,
        stage => $stage,
        run   => \&run_in,
    );
    PerlMsvc::Build::CPAN::install_locked_modules(
        root            => $root,
        out             => $out,
        stage           => $stage,
        target_perl     => $perl,
        work            => File::Spec->catdir( $out, 'work', 'cpan' ),
        cache           => File::Spec->catdir( $out, 'cpan-cache' ),
        openssl_prefix  => $openssl_prefix,
        native_prefixes => $client_prefixes,
        resume          => $resume,
        run             => \&run_in,
        test            => $test,
    );
    PerlMsvc::Build::OpenSSL::bundle_net_ssleay_dlls(
        stage          => $stage,
        openssl_prefix => $openssl_prefix,
    );
    PerlMsvc::Build::ReadLine::build_and_stage(
        root        => $root,
        out         => $out,
        stage       => $stage,
        target_perl => $perl,
        run         => \&run_in,
        test        => $test,
    );
    package_metadata( root => $root, source => $source, stage => $stage );
    return;
}

sub parse_options {
    GetOptions(
        'target=s' => \$target,
        'arch=s'   => \$arch,
        'test!'    => \$test,
        'resume=s' => \$resume,
        'help'     => \$help,
    ) or usage();
    if ($help) {
        usage();
    }
    if ( !( $arch eq 'x64' ) ) {
        die "Only x64 is supported\n";
    }
    if ( defined $resume && $target ne 'modules' ) {
        die "--resume requires --target modules\n";
    }
    if (!(     $target eq 'core'
            || $target eq 'portable'
            || $target eq 'modules'
            || $target eq 'verify'
            || $target eq 'package'
            || $target eq 'msi'
        )
        )
    {
        die
            "Supported targets: core, portable, modules, verify, package, msi\n";
    }
    if ( !( $OSNAME eq 'MSWin32' ) ) {
        die "This build requires Windows\n";
    }
    return;
}

sub validate_environment {
    if ( !( -f File::Spec->catfile( $source, 'win32', 'Makefile' ) ) ) {
        die "Perl submodule is missing\n";
    }
    my $pinned   = 'e634cc838fb1785dfafb5d13b52807ea16b5c52c';
    my $revision = capture( 'git', '-C', $source, 'rev-parse', 'HEAD' );
    chomp $revision;
    if ( !( $revision eq $pinned ) ) {
        die "Perl submodule is at $revision, expected $pinned\n";
    }
    for my $command (qw(cl nmake link)) {
        my $found = system 'cmd', '/d', '/c', "where $command >nul 2>nul";
        if ( $found != 0 ) {
            die
                "$command is unavailable; run from an x64 Visual Studio Developer Command Prompt\n";
        }
    }
    if (!(     ( $ENV{VSCMD_ARG_TGT_ARCH} // q{} ) eq 'x64'
            || ( $ENV{Platform} // q{} ) eq 'x64'
        )
        )
    {
        die "Use an x64 MSVC Developer Command Prompt\n";
    }
    my ($vs_major)
        = ( ( $ENV{VSCMD_VER} // $ENV{VisualStudioVersion} // q{} )
        =~ /^(\d+)/xms );
    if ( !( $vs_major && $vs_major == TOOLCHAIN_VERSION_18 ) ) {
        die
            "Bundled Term::ReadLine::Gnu requires Visual Studio 2026 (v145)\n";
    }
    my ( $tools_major, $tools_minor )
        = ( ( $ENV{VCToolsVersion} // q{} ) =~ /^(\d+)[.](\d+)/xms );
    if (  !$tools_major
        || $tools_major != TOOLCHAIN_VERSION_14
        || !defined $tools_minor
        || $tools_minor < MINIMUM_TOOLSET_MINOR )
    {
        die "Select the Visual C++ v145 x64 toolset\n";
    }
    my %cctype = (
        TOOLCHAIN_VERSION_14() => 'MSVC140',
        TOOLCHAIN_VERSION_15() => 'MSVC141',
        TOOLCHAIN_VERSION_16() => 'MSVC142',
        TOOLCHAIN_VERSION_17() => 'MSVC143',
        TOOLCHAIN_VERSION_18() => 'MSVC145',
    );
    if ( !( $vs_major && $cctype{$vs_major} ) ) {
        die "Unsupported or unknown Visual Studio toolset\n";
    }
    return $cctype{$vs_major};
}

sub usage {
    print
        "Usage: perl build.pl [--target core|portable|modules|verify|package|msi] [--arch x64] [--test] [--resume CPAN-DISTRIBUTION]\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    exit 0;
}
