package PerlMsvc::Build::Verify;
use strict;
use warnings;
use English qw(-no_match_vars);
sub DOLLAR_SIGN () { return q{$}; }
sub AT_SIGN ()     { return q{@}; }
our $VERSION = '0.1.0';
use utf8;
use Carp           qw(croak);
use Encode         qw(encode);
use File::Basename qw(dirname);
use File::Find     qw(find);
use File::Path     qw(make_path);
use File::Spec;
use IO::Uncompress::Unzip qw($UnzipError);
use MIME::Base64          qw(encode_base64);
use Exporter              qw(import);
use PerlMsvc::Build::Util
    qw(capture run_in copy_tree copy_unzip_entry write_file);
our @EXPORT_OK
    = qw(verify_stage verify_relocation verify_zip verify_launchers);

sub verify_stage {
    my ( $prefix, $output ) = @ARG;
    local $ENV{PERL5LIB}            = undef;
    local $ENV{PERLLIB}             = undef;
    local $ENV{PERL5OPT}            = undef;
    local $ENV{PERL_LOCAL_LIB_ROOT} = undef;
    local $ENV{PERL_MM_OPT}         = undef;
    local $ENV{PERL_MB_OPT}         = undef;
    my $sdk = File::Spec->catdir( $prefix, 'sdk', 'openssl' );

    if ( -d $sdk ) {
        die "Unusable OpenSSL development files remain in the stage: $sdk\n";
    }
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $path = $File::Find::name;
                if ( -f $path
                    && $path
                    =~ m{[\\/]auto[\\/]Net[\\/]SSLeay[\\/]SSLeay[.]dll\z}ixms
                    )
                {
                    push @xs, $path;
                }
            }
        },
        $prefix
    );
    if ( !( @xs == 1 ) ) {
        die "Expected one bundled Net::SSLeay XS DLL\n";
    }
    for my $name (qw(libcrypto-3-x64.dll libssl-3-x64.dll)) {
        my $path = File::Spec->catfile( dirname( $xs[0] ), $name );
        if ( !( -s $path ) ) {
            die "Missing private OpenSSL DLL: $path\n";
        }
    }
    for my $name (
        'site/lib/PDL/Core/pdl-msvc-complex.h',
        'licenses/native/llvm-compiler-rt/LICENSE.TXT'
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            die "Missing PDL support file: $path\n";
        }
    }
    verify_bundled_modules( $prefix, $output );
    test_b_c( File::Spec->catfile( $prefix, 'bin', 'perl.exe' ),
        $output, "stage-$PID" );
    verify_https( File::Spec->catfile( $prefix, 'bin', 'perl.exe' ),
        $output );
    return;
}

sub verify_relocation {
    my ( $prefix, $output ) = @ARG;
    my $verify = File::Spec->catdir( $output, 'verify' );
    make_path($verify);
    my $moved = File::Spec->catdir( $verify, "Moved Perl $PID" );
    copy_tree( $prefix, $moved );
    my $unicode_path = File::Spec->catdir( $verify, "Moved Perl Ω $PID" );

    # Windows can copy this path even when the Perl ANSI bootstrap cannot
    # derive its library paths from it without an 8.3 filename alias.
    _copy_unicode_tree( $prefix, $unicode_path, $output );
    my $perl = File::Spec->catfile( $moved, 'bin', 'perl.exe' );
    local $ENV{PERL5LIB}             = undef;
    local $ENV{PERLLIB}              = undef;
    local $ENV{PERL5OPT}             = undef;
    local $ENV{PERL_LOCAL_LIB_ROOT}  = undef;
    local $ENV{PERL_MM_OPT}          = undef;
    local $ENV{PERL_MB_OPT}          = undef;
    local $ENV{PERL_MSVC_BUILD_ROOT} = $prefix;
    my $check
        = q{use Config; use Cwd; use List::Util; use DynaLoader; }
        . q{die "bad version" unless }
        . DOLLAR_SIGN
        . q{] >= 5.044; }
        . q<die "old path in Config" if grep { defined(>
        . DOLLAR_SIGN
        . q{_) && index(lc(}
        . DOLLAR_SIGN
        . q{_), lc(}
        . DOLLAR_SIGN
        . q[ENV{PERL_MSVC_BUILD_ROOT})) >= 0 } values %Config; ]
        . q<die "old path in INC" if grep { index(lc(>
        . DOLLAR_SIGN
        . q{_), lc(}
        . DOLLAR_SIGN
        . q[ENV{PERL_MSVC_BUILD_ROOT})) >= 0 } ]
        . AT_SIGN
        . q{INC; }
        . q{die "bad install root" unless index(lc(}
        . DOLLAR_SIGN
        . q<Config{installprefix}), lc(>
        . DOLLAR_SIGN
        . q{^X)) == 0 || -d }
        . DOLLAR_SIGN
        . q<Config{installprefix};>;
    my $check_script
        = File::Spec->catfile( $verify, "runtime-check-$PID.pl" );
    write_file( $check_script, $check . "\n" );
    run_in( $output, $perl, $check_script );
    verify_bundled_modules( $moved, $output );
    test_b_c( $perl, $output, "moved-$PID" );
    verify_https( $perl, $output );
    test_xs( $perl, $output, "moved-$PID" );

    my $moved_again
        = File::Spec->catdir( $output, 'verify', "Moved again $PID" );
    copy_tree( $moved, $moved_again );
    my $perl_again = File::Spec->catfile( $moved_again, 'bin', 'perl.exe' );
    run_in( $output, $perl_again, '-MRelocProbe', '-e',
        'die unless RelocProbe::answer() == 42' );
    verify_bundled_modules( $moved_again, $output );
    verify_https( $perl_again, $output );
    return;
}

sub _copy_unicode_tree {
    my ( $source, $destination, $output ) = @ARG;
    my $quoted_source      = $source;
    my $quoted_destination = $destination;
    $quoted_source      =~ s/'/''/gxms;
    $quoted_destination =~ s/'/''/gxms;
    my $robocopy = File::Spec->catfile( $ENV{SystemRoot} || 'C:\\Windows',
        'System32', 'robocopy.exe' );
    $robocopy =~ s/'/''/gxms;
    my $script
        = DOLLAR_SIGN
        . q{ErrorActionPreference = 'Stop'; }
        . "& '$robocopy' '$quoted_source' '$quoted_destination' "
        . q{/E /XJ /COPY:DAT /DCOPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS /NP; }
        . q{if (}
        . DOLLAR_SIGN
        . q{LASTEXITCODE -ge 8) { throw 'Cannot copy Unicode test tree' }; }
        . "if (!(Test-Path -LiteralPath '$quoted_destination\\bin\\perl.exe')) "
        . q!{ throw 'Cannot access Unicode test directory' }; !
        . "if (!(Test-Path -LiteralPath '$quoted_destination\\lib\\strict.pm')) "
        . q!{ throw 'Cannot access Unicode Perl library directory' }!;
    my $encoded    = encode_base64( encode( 'UTF-16LE', $script ), q{} );
    my $powershell = File::Spec->catfile( $ENV{SystemRoot} || 'C:\\Windows',
        'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe' );
    run_in( $output, $powershell, '-NoProfile', '-NonInteractive',
        '-EncodedCommand', $encoded );
    return;
}

sub verify_https {
    my ( $perl, $output ) = @ARG;
    my $test
        = File::Spec->catfile( dirname($output), 't', 'verify-https.pl' );
    if ( !( -f $test ) ) {
        die "Missing HTTPS verification script: $test\n";
    }
    local $ENV{PERL5LIB}             = undef;
    local $ENV{PERLLIB}              = undef;
    local $ENV{SSL_CERT_FILE}        = undef;
    local $ENV{SSL_CERT_DIR}         = undef;
    local $ENV{PERL_LWP_SSL_CA_FILE} = undef;
    local $ENV{PATH}
        = File::Spec->catdir( $ENV{SystemRoot} || 'C:\\Windows', 'System32' );
    run_in( $output, $perl, $test );
    return;
}

sub verify_bundled_modules {
    my ( $prefix, $output ) = @ARG;
    my $perl = File::Spec->catfile( $prefix, 'bin', 'perl.exe' );
    my $test
        = File::Spec->catfile( dirname($output), 't', 'verify-bundle.pl' );
    if ( !( -f $test ) ) {
        die "Missing bundled module verification script: $test\n";
    }
    local $ENV{PERL5LIB}    = undef;
    local $ENV{PERLLIB}     = undef;
    local $ENV{TCL_LIBRARY} = undef;
    local $ENV{TK_LIBRARY}  = undef;
    local $ENV{TCLLIBPATH}  = undef;
    local $ENV{PATH}
        = File::Spec->catdir( $ENV{SystemRoot} || 'C:\\Windows', 'System32' );
    run_in( $output, $perl, $test );
    return;
}

sub test_b_c {
    my ( $perl, $output, $tag ) = @ARG;
    my $bin     = dirname($perl);
    my $fixture = File::Spec->catdir( $output, 'verify', "bc fixture $tag" );
    make_path($fixture);
    my $script = File::Spec->catfile( $fixture, 'hello.pl' );
    my $exe    = File::Spec->catfile( $fixture, 'hello.exe' );
    write_file( $script, "print qq(B C compiler probe\\n);\n" );
    local $ENV{PATH} = $bin . q{;} . ( $ENV{PATH} // q{} );
    run_in( $fixture, File::Spec->catfile( $bin, 'perlcc.bat' ),
        '-o', $exe, $script );

    if ( !( -s $exe ) ) {
        die "B::C did not produce $exe\n";
    }
    my $result = capture($exe);
    if ( !( $result eq "B C compiler probe\n" ) ) {
        die "B::C compiled program returned unexpected output: $result\n";
    }
    return;
}

sub test_xs {
    my ( $perl, $output, $tag ) = @ARG;
    local $ENV{TCL_LIBRARY} = undef;
    local $ENV{TK_LIBRARY}  = undef;
    local $ENV{TCLLIBPATH}  = undef;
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
        <<'XS'
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include <windows.h>
MODULE = RelocProbe PACKAGE = RelocProbe
int
answer()
CODE:
  RETVAL = 42;
OUTPUT:
  RETVAL

SV *
loaded_dll_path(name)
    const char *name
PREINIT:
  HMODULE module;
  char path[MAX_PATH + 1];
  DWORD length;
CODE:
  module = GetModuleHandleA(name);
  length = module ? GetModuleFileNameA(module, path, sizeof(path)) : 0;
  RETVAL = length ? newSVpvn(path, length) : newSV(0);
OUTPUT:
  RETVAL
XS
    );
    run_in( $fixture, $perl,   'Makefile.PL', 'INSTALLDIRS=site' );
    run_in( $fixture, 'nmake', '/nologo' );
    run_in( $fixture, 'nmake', '/nologo', 'install' );
    my $check = File::Spec->catfile( $fixture, 'check-dlls.pl' );
    write_file( $check, <<'PERL' );
use strict;
use warnings;
use RelocProbe;
die "XS probe failed\n" unless RelocProbe::answer() == 42;
for my $name (qw(
    libcrypto-3-x64.dll libffi-8.dll libexpat.dll libgd.dll libdb53.dll
    liblzma.dll libxml2.dll libxslt.dll libexslt.dll libssh2.dll
    libgmp-6.dll libmpfr-6.dll libmpc-3.dll
)) {
    die "$name loaded at startup\n"
        if defined RelocProbe::loaded_dll_path($name);
}
my $order = shift(@ARGV) // 'net-first';
if ($order eq 'database-first') {
    require DBD::Pg;
    require DBD::mysql;
    require Net::SSLeay;
}
else {
    require Net::SSLeay;
    require DBD::Pg;
    require DBD::mysql;
}
require FFI::Platypus;
require XML::Parser::Expat;
require GD;
require BerkeleyDB;
require DB_File;
require Compress::Raw::Lzma;
require XML::LibXML;
require XML::LibXSLT;
require Net::SSH2;
require Math::GMP;
require Math::Prime::Util::GMP;
require Math::BigInt::GMP;
require Math::MPFR;
require Math::MPC;
my $root = $^X;
$root =~ s{[\\/]bin[\\/][^\\/]+$}{}i;
$root =~ tr{\\}{/};
for my $entry (
    [ 'libpq.dll', 'auto/DBD/Pg' ],
    [ 'libintl-8.dll', 'auto/DBD/Pg' ],
    [ 'libiconv-2.dll', 'auto/DBD/Pg' ],
    [ 'libmysql.dll', 'auto/DBD/mysql' ],
    [ 'libffi-8.dll', 'auto/FFI/Platypus' ],
    [ 'libexpat.dll', 'auto/XML/Parser/Expat' ],
    [ 'libgd.dll', 'auto/GD' ],
    [ 'liblzma.dll', 'auto/Compress/Raw/Lzma' ],
    [ 'libxslt.dll', 'auto/XML/LibXSLT' ],
    [ 'libexslt.dll', 'auto/XML/LibXSLT' ],
    [ 'libssh2.dll', 'auto/Net/SSH2' ],
    [ 'libmpfr-6.dll', 'auto/Math/MPFR' ],
    [ 'libmpc-3.dll', 'auto/Math/MPC' ],
) {
    my ( $name, $folder ) = @{$entry};
    my $path = RelocProbe::loaded_dll_path($name);
    die "Missing $name\n" unless defined $path;
    $path =~ tr{\\}{/};
    die "Wrong DLL: $path\n"
        unless index(lc($path), lc($root)) == 0
        && $path =~ m{/\Q$folder\E/\Q$name\E$}i;
}
my $xml_path = RelocProbe::loaded_dll_path('libxml2.dll');
die "Missing libxml2.dll\n" unless defined $xml_path;
$xml_path =~ tr{\\}{/};
die "Wrong libxml2 DLL: $xml_path\n"
    unless index(lc($xml_path), lc($root)) == 0
    && $xml_path =~ m{/auto/XML/(?:LibXML|LibXSLT)/libxml2\.dll$}i;
my $gmp_path = RelocProbe::loaded_dll_path('libgmp-6.dll');
die "Missing libgmp-6.dll\n" unless defined $gmp_path;
$gmp_path =~ tr{\\}{/};
die "Wrong GMP DLL: $gmp_path\n"
    unless index(lc($gmp_path), lc($root)) == 0
    && $gmp_path
    =~ m{/auto/Math/(?:GMP|BigInt/GMP|Prime/Util/GMP|MPFR|MPC)/libgmp-6\.dll$}i;
my $berkeley_path = RelocProbe::loaded_dll_path('libdb53.dll');
die "Missing libdb53.dll\n" unless defined $berkeley_path;
$berkeley_path =~ tr{\\}{/};
die "Wrong Berkeley DB DLL: $berkeley_path\n"
    unless index(lc($berkeley_path), lc($root)) == 0
    && $berkeley_path
    =~ m{/auto/(?:BerkeleyDB|DB_File)/libdb53\.dll$}i;
for my $name (qw(libcrypto-3-x64.dll libssl-3-x64.dll)) {
    my $path = RelocProbe::loaded_dll_path($name);
    die "Missing $name\n" unless defined $path;
    $path =~ tr{\\}{/};
    die "Wrong DLL: $path\n"
        unless index(lc($path), lc($root)) == 0
        && $path =~ m{/auto/(?:Net/SSLeay|DBD/Pg|DBD/mysql)/\Q$name\E$}i;
}
PERL
    my $conflict = File::Spec->catdir( $fixture, 'conflicting-dlls' );
    make_path($conflict);

    for my $name (
        qw(libcrypto-3-x64.dll libssl-3-x64.dll libpq.dll libintl-8.dll libiconv-2.dll libmysql.dll libffi-8.dll libexpat.dll libgd.dll libdb53.dll liblzma.dll libxml2.dll libxslt.dll libexslt.dll libssh2.dll libgmp-6.dll libmpfr-6.dll libmpc-3.dll tcl91.dll tcl9tk91.dll libtommath.dll zlib1.dll)
        )
    {
        write_file( File::Spec->catfile( $conflict, $name ), q{} );
    }
    local $ENV{PATH}
        = $conflict . q{;}
        . File::Spec->catdir( $ENV{SystemRoot} || 'C:\\Windows', 'System32' );
    run_in( $output, $perl, $check, 'net-first' );
    run_in( $output, $perl, $check, 'database-first' );

    my $math_check = File::Spec->catfile( $fixture, 'check-math-xs.pl' );
    write_file( $math_check, <<'MATH_PERL' );
use strict;
use warnings;
use RelocProbe;
my $module = shift @ARGV // die "Missing math module name\n";
my %expected = map { $_ => 1 } qw(
    Math::MPFR Math::MPFR::Random Math::MPFR::Prec Math::MPFR::V
    Math::MPC Math::MPC::Ball Math::MPC::Constant Math::MPC::Radius
);
die "Unexpected math module $module\n" unless $expected{$module};
(my $file = "$module.pm") =~ s{::}{/}g;
require $file;
my $root = $^X;
$root =~ s{[\\/]bin[\\/][^\\/]+$}{}i;
$root =~ tr{\\}{/};
my @libraries = qw(libgmp-6.dll libmpfr-6.dll);
push @libraries, 'libmpc-3.dll' if $module =~ /^Math::MPC/;
for my $name (@libraries) {
    my $path = RelocProbe::loaded_dll_path($name);
    if (!(defined $path)) { next; }
    $path =~ tr{\\}{/};
    die "Wrong $name for $module: $path\n"
        unless index(lc($path), lc($root)) == 0
        && $path =~ m{/auto/Math/(?:MPFR|MPC)(?:/[A-Za-z]+)?/\Q$name\E$}i;
}
MATH_PERL
    for my $module (
        qw(Math::MPFR Math::MPFR::Random Math::MPFR::Prec Math::MPFR::V
        Math::MPC Math::MPC::Ball Math::MPC::Constant Math::MPC::Radius)
        )
    {
        run_in( $output, $perl, $math_check, $module );
    }

    my $consumer_check
        = File::Spec->catfile( $fixture, 'check-native-consumer.pl' );
    write_file( $consumer_check, <<'CONSUMER_PERL' );
use strict;
use warnings;
use RelocProbe;
my $module = shift @ARGV // die "Missing native consumer name\n";
my %expected = (
    DB_File => [ [ 'libdb53.dll', 'auto/DB_File' ] ],
    'FFI::Raw' => [ [ 'libffi-8.dll', 'auto/FFI/Raw' ] ],
    'XML::LibXSLT' => [
        [ 'libxml2.dll', 'auto/XML/LibXML' ],
        [ 'libxslt.dll', 'auto/XML/LibXSLT' ],
        [ 'libexslt.dll', 'auto/XML/LibXSLT' ],
    ],
    'Net::SSH2' => [
        [ 'libssh2.dll', 'auto/Net/SSH2' ],
        [ 'libcrypto-3-x64.dll', 'auto/Net/SSH2' ],
    ],
    'Math::BigInt::GMP' => [
        [ 'libgmp-6.dll', 'auto/Math/BigInt/GMP' ]
    ],
    'Math::Prime::Util::GMP' => [
        [ 'libgmp-6.dll', 'auto/Math/Prime/Util/GMP' ]
    ],
);
my $libraries = $expected{$module}
    // die "Unexpected native consumer $module\n";
for my $entry (@{$libraries}) {
    my $name = $entry->[0];
    die "$name loaded before $module\n"
        if defined RelocProbe::loaded_dll_path($name);
}
(my $file = "$module.pm") =~ s{::}{/}g;
require $file;
my $root = $^X;
$root =~ s{[\\/]bin[\\/][^\\/]+$}{}i;
$root =~ tr{\\}{/};
for my $entry (@{$libraries}) {
    my ( $name, $folder ) = @{$entry};
    my $path = RelocProbe::loaded_dll_path($name);
    die "Missing $name for $module\n" unless defined $path;
    $path =~ tr{\\}{/};
    die "Wrong $name for $module: $path\n"
        unless index(lc($path), lc($root)) == 0
        && $path =~ m{/\Q$folder\E/\Q$name\E$}i;
}
CONSUMER_PERL
    for my $module (
        qw(DB_File FFI::Raw XML::LibXSLT Net::SSH2
        Math::BigInt::GMP Math::Prime::Util::GMP)
        )
    {
        run_in( $output, $perl, $consumer_check, $module );
    }

    my $crypt_check = File::Spec->catfile( $fixture, 'check-crypt-xs.pl' );
    write_file( $crypt_check, <<'CRYPT_PERL' );
use strict;
use warnings;
use RelocProbe;
my $module = shift @ARGV // die "Missing Crypt module name\n";
my %expected = map { $_ => 1 } qw(
    Crypt::OpenSSL::AES Crypt::OpenSSL::Bignum Crypt::OpenSSL::DSA
    Crypt::OpenSSL::Random Crypt::OpenSSL::RSA Crypt::OpenSSL::X509
    Crypt::SSLeay
);
die "Unexpected Crypt module $module\n" unless $expected{$module};
(my $file = "$module.pm") =~ s{::}{/}g;
require $file;
my $root = $^X;
$root =~ s{[\\/]bin[\\/][^\\/]+$}{}i;
$root =~ tr{\\}{/};
my $folder = $module;
$folder =~ s{::}{/}g;
if ($module eq 'Crypt::OpenSSL::RSA') {
    my $adjacent = "$root/site/lib/auto/Crypt/OpenSSL/RSA/libcrypto-3-x64.dll";
    die "Missing RSA-adjacent libcrypto-3-x64.dll\n" unless -s $adjacent;
    $folder = 'Crypt/OpenSSL/Bignum';
}
my @libraries = ('libcrypto-3-x64.dll');
push @libraries, 'libssl-3-x64.dll' if $module eq 'Crypt::SSLeay';
for my $name (@libraries) {
    my $path = RelocProbe::loaded_dll_path($name);
    die "Missing $name for $module\n" unless defined $path;
    $path =~ tr{\\}{/};
    die "Wrong $name for $module: $path\n"
        unless index(lc($path), lc($root)) == 0
        && $path =~ m{/auto/\Q$folder\E/\Q$name\E$}i;
}
CRYPT_PERL
    for my $module (
        qw(Crypt::OpenSSL::AES Crypt::OpenSSL::Bignum Crypt::OpenSSL::DSA
        Crypt::OpenSSL::Random Crypt::OpenSSL::RSA Crypt::OpenSSL::X509
        Crypt::SSLeay)
        )
    {
        run_in( $output, $perl, $crypt_check, $module );
    }

    my $tcl_check = File::Spec->catfile( $fixture, 'check-tcl-dlls.pl' );
    write_file( $tcl_check, <<'TCL_PERL' );
use strict;
use warnings;
use RelocProbe;
for my $name (qw(tcl91.dll tcl9tk91.dll zlib1.dll libtommath.dll)) {
    die "$name loaded at startup\n"
        if defined RelocProbe::loaded_dll_path($name);
}
require Tcl;
require Tcl::Tk;
my $root = $^X;
$root =~ s{[\\/]bin[\\/][^\\/]+$}{}i;
$root =~ tr{\\}{/};
for my $name (qw(tcl91.dll zlib1.dll libtommath.dll)) {
    my $path = RelocProbe::loaded_dll_path($name);
    die "Missing $name after loading Tcl\n" unless defined $path;
    $path =~ tr{\\}{/};
    die "Wrong $name: $path\n"
        unless index(lc($path), lc($root)) == 0
        && $path =~ m{/site/native/tcltk/bin/\Q$name\E$}i;
}
die "Missing bundled tcl9tk91.dll\n"
    unless -s "$root/site/native/tcltk/bin/tcl9tk91.dll";
TCL_PERL
    run_in( $output, $perl, $tcl_check );
    return;
}

sub verify_zip {
    my ( $archive, $output ) = @ARG;
    local $ENV{PERL5LIB}            = undef;
    local $ENV{PERLLIB}             = undef;
    local $ENV{PERL5OPT}            = undef;
    local $ENV{PERL_LOCAL_LIB_ROOT} = undef;
    local $ENV{PERL_MM_OPT}         = undef;
    local $ENV{PERL_MB_OPT}         = undef;
    my $dest = File::Spec->catdir( $output, 'verify', "Extracted ZIP $PID" );
    make_path($dest);
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open ZIP: $UnzipError\n";

    while (1) {
        my $name = $reader->getHeaderInfo->{Name};
        if ( $name =~ m{(?:^/|^\\|^[[:alpha:]]:|(?:^|/)[.][.](?:/|$))}xms ) {
            die "Unsafe ZIP entry $name\n";
        }
        my @parts = split m{/}xms, $name;
        my $path  = File::Spec->catfile( $dest, @parts );
        make_path( dirname($path) );
        open my $fh, '>:raw', $path
            or croak "Cannot extract $path: $OS_ERROR";
        copy_unzip_entry( $reader, $fh, $archive );
        close $fh or croak 'Cannot close file: ' . $OS_ERROR;
        if ( !( $reader->nextStream() ) ) { last; }
    }
    my $perl = File::Spec->catfile( $dest, 'perl-msvc-5.44.0-x64', 'bin',
        'perl.exe' );
    my $package_root = File::Spec->catdir( $dest, 'perl-msvc-5.44.0-x64' );
    for my $name (
        qw(README.win32 README-perl-msvc.txt strawberry-5.42-target.json gui-target.json licenses)
        )
    {
        my $path = File::Spec->catfile( $package_root, $name );
        if ( -e $path ) {
            croak "ZIP included excluded package content: $path\n";
        }
    }
    my $check
        = File::Spec->catfile( $output, 'verify', "zip-runtime-$PID.pl" );
    write_file( $check,
        "use strict; use warnings; use Config; die qq(Bad ZIP install prefix\\n) unless -d \$Config{installprefix};\n"
    );
    run_in( $output, $perl, $check );
    verify_bundled_modules(
        File::Spec->catdir( $dest, 'perl-msvc-5.44.0-x64' ), $output );
    test_b_c( $perl, $output, "zip-$PID" );
    verify_https( $perl, $output );
    verify_launchers( File::Spec->catdir( $dest, 'perl-msvc-5.44.0-x64' ),
        $output );
    test_xs( $perl, $output, "zip-$PID" );
    return;
}

sub verify_launchers {
    my ( $prefix, $output ) = @ARG;
    local $ENV{PERL5LIB}            = undef;
    local $ENV{PERLLIB}             = undef;
    local $ENV{PERL5OPT}            = undef;
    local $ENV{PERL_LOCAL_LIB_ROOT} = undef;
    local $ENV{PERL_MM_OPT}         = undef;
    local $ENV{PERL_MB_OPT}         = undef;
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    my $sitebin = File::Spec->catdir( $prefix, 'site', 'bin' );
    my $perl    = File::Spec->catfile( $bin, 'perl.exe' );
    my $built
        = File::Spec->catdir( $output, 'stage', 'perl-msvc-5.44.0-x64' );
    make_path($sitebin);
    my $script = File::Spec->catfile( $sitebin, 'portable-probe.pl' );
    my $batch  = File::Spec->catfile( $sitebin, 'portable-probe.bat' );
    write_file( $script,
        "#!$built\\bin\\perl.exe\nprint qq(portable launcher ok\\n);\n" );
    my $make_launcher
        = File::Spec->catfile( $output, 'verify', "make-launcher-$PID.pl" );
    write_file( $make_launcher,
        "use strict; use warnings; use ExtUtils::PL2Bat; ExtUtils::PL2Bat::pl2bat(in => \$ARGV[0], out => \$ARGV[1]);\n"
    );
    run_in( $output, $perl, $make_launcher, $script, $batch );

    for my $directory ( $bin, $sitebin ) {
        if ( !( -d $directory ) ) { next; }
        find(
            {   no_chdir => 1,
                wanted   => sub {
                    my $file = $File::Find::name;
                    if ( !( -f $file && $file =~ /[.]bat\z/ixms ) ) {
                        return;
                    }
                    open my $in, '<:raw', $file
                        or croak "Cannot read $file: $OS_ERROR";
                    local $INPUT_RECORD_SEPARATOR = undef;
                    my $body = <$in>;
                    close $in or croak 'Cannot close file: ' . $OS_ERROR;
                    if ( $body
                        =~ m{^[#]![[:alpha:]]:[^\r\n]*perl(?:[.]exe)?}ixms )
                    {
                        die "Absolute Perl shebang remains in $file\n";
                    }
                    if ( $body =~ /^\@perl[ \t]/ixms ) {
                        die "Launcher depends on Perl in PATH: $file\n";
                    }
                    $body =~ tr{\\}{/};
                    my $build_path = $built;
                    $build_path =~ tr{\\}{/};
                    if ( index( lc($body), lc $build_path ) >= 0 ) {
                        die "Build path remains in $file\n";
                    }
                }
            },
            $directory
        );
    }
    local $ENV{PATH}
        = File::Spec->catdir( $ENV{SystemRoot} || 'C:\\Windows', 'System32' );
    run_in( $output, File::Spec->catfile( $bin, 'prove.bat' ), '--version' );
    run_in( $output, File::Spec->catfile( $bin, 'perlivp.bat' ), '-p' );
    for my $tool (
        qw(perltidy perlcritic ack cpanm dzil carton dbicadmin tpage ttree))
    {
        my $launcher = File::Spec->catfile( $bin, "$tool.bat" );
        if ( !( -f $launcher ) ) {
            die "Missing bundled launcher: $launcher\n";
        }
    }
    for my $tool (qw(perltidy perlcritic ack cpanm dzil carton)) {
        my $launcher = File::Spec->catfile( $bin, "$tool.bat" );
        run_in( $output, $launcher, '--version' );
    }
    run_in( $output, $batch );
    return;
}
1;
