package main;

use strict;
use warnings;
use Cwd            qw(abs_path getcwd);
use File::Basename qw(dirname);
use File::Spec     ();
use File::Temp     qw(tempdir);

require HTTP::Tiny;
require LWP::UserAgent;
require LWP::Protocol::https;
require IO::Socket::SSL;
require Net::SSLeay;
require Mozilla::CA;
require Perl::Tidy;
require Perl::Critic;
require DBIx::Class;
require Moose;
require Template;
require App::Ack;
require App::cpanminus;
require Dist::Zilla;
require Carton;
require DBI;
require DBD::SQLite;
require DBD::Pg;
require DBD::mysql;
require YAML;
require Log::Log4perl;
require Term::ReadKey;
require Term::ReadLine;
require Test::Simple;
require Test::Differences;
require Test2::Suite;
require Getopt::Long;
require Type::Tiny;
{
    local $ENV{NYTPROF} = 'start=no';
    require Devel::NYTProf;
    die "Devel::NYTProf has no zlib compression support\n"
        if Devel::NYTProf::Constants::NYTP_DEFAULT_COMPRESSION() != 6
        || Devel::NYTProf::Constants::NYTP_ZLIB_VERSION() eq '0';
}
require AnyEvent;
require Dancer2;
require Mojolicious;
require Plack;
require CHI;
require Redis;
require Email::Sender;
require JSON::XS;
require Minion;
require Rex;
require POE;
require PDL;
require Catalyst;
require IO::Async;
require Future;
require FFI::Platypus;
require XML::Parser;
require GD;
require Imager;
require Imager::Font::W32;
require Math::Prime::Util::GMP;
require Math::BigInt::GMP;

verify_pdl();
verify_nytprof_zlib();

my $term = Term::ReadLine->new('Perl MSVC bundle test');
die "GNU ReadLine backend unavailable\n"
    unless $term->ReadLine eq 'Term::ReadLine::Gnu';

my $database = DBI->connect( 'dbi:SQLite:dbname=:memory:', q{}, q{},
    { RaiseError => 1, AutoCommit => 1 } );
die "Cannot open the bundled SQLite driver\n" unless $database;
$database->do('CREATE TABLE bundle_probe (value INTEGER NOT NULL)');
$database->do('INSERT INTO bundle_probe (value) VALUES (42)');
my ($value) = $database->selectrow_array('SELECT value FROM bundle_probe');
die "Bundled SQLite query failed\n" unless defined $value && $value == 42;
$database->disconnect;

my $template = Template->new;
my $rendered = q{};
$template->process( \q{Hello [% name %]}, { name => 'Perl' }, \$rendered )
    or die "Bundled Template Toolkit failed: " . $template->error . "\n";
die "Bundled Template Toolkit returned unexpected output\n"
    unless $rendered eq 'Hello Perl';

my $yaml = YAML::Load( YAML::Dump( { value => 42 } ) );
die "Bundled YAML round trip failed\n"
    unless ref $yaml eq 'HASH' && $yaml->{value} == 42;

my $json = JSON::XS::decode_json( JSON::XS::encode_json( { value => 42 } ) );
die "Bundled JSON::XS round trip failed\n"
    unless ref $json eq 'HASH' && $json->{value} == 42;

verify_graphics_and_math();

my $cache = CHI->new( driver => 'Memory', datastore => {} );
$cache->set( bundle_probe => 42 );
die "Bundled CHI memory cache failed\n"
    unless $cache->get('bundle_probe') == 42;

die "Bundled Future completion failed\n"
    unless Future->done(42)->get == 42;

my $event = AnyEvent->condvar;
$event->send(42);
die "Bundled AnyEvent condition variable failed\n"
    unless $event->recv == 42;

my $ffi = FFI::Platypus->new( api => 2, lib => 'kernel32.dll' );
my $process_id
    = $ffi->function( 'GetCurrentProcessId', [] => 'uint32' )->call;
die "Bundled FFI::Platypus call failed\n" unless $process_id;

my $xml_parser = XML::Parser->new;
$xml_parser->parse('<root><value>42</value></root>');

verify_target_distributions();
verify_gui_paths();

print "Bundled modules and local smoke checks passed\n";

sub verify_graphics_and_math {
    my $image = GD::Image->new( 3, 3 );
    die "Bundled GD image creation failed\n" unless $image;
    my $gif = $image->gif;
    die "Bundled GD GIF encoding failed\n"
        unless defined $gif && substr( $gif, 0, 3 ) eq 'GIF';

    die "Bundled GMP prime calculation failed\n"
        unless Math::Prime::Util::GMP::is_prime(97);
    return;
}

sub verify_target_distributions {
    my $package_root = dirname( dirname($^X) );
    my $test         = File::Spec->catfile( dirname(__FILE__),
        'verify-target-modules.pl' );
    die "Missing target distribution verification script: $test\n"
        unless -f $test;
    for my $inventory ( [ 'strawberry-5.42-target.json', 441 ],
        [ 'gui-target.json', 4 ] )
    {
        my ( $name, $count ) = @{$inventory};
        my $manifest = File::Spec->catfile( $package_root, $name );
        my $status   = system $^X, $test, '--prefix', $package_root,
            '--manifest', $manifest, '--count', $count;
        die "$name verification failed with status $status\n"
            unless $status == 0;
    }
    return;
}

sub verify_gui_paths {
    my $package_root = dirname( dirname($^X) );
    require Prima::Config;
    my $config;
    {
        no warnings 'once';                   ## no critic (ProhibitNoWarnings) -- Only the generated Prima::Config hash is accessed here.
        $config = \%Prima::Config::Config;    ## no critic (ProhibitPackageVars) -- Prima::Config exposes its paths only through this hash.
    }
    for my $entry (
        [ gencls  => [qw(bin prima-gencls.bat)] ],
        [ tmlink  => [qw(bin prima-tmlink.bat)] ],
        [ libname => [qw(site lib auto Prima Prima.lib)] ],
        [ dlname  => [qw(site lib auto Prima Prima.dll)] ]
        )
    {
        my ( $key, $parts ) = @{$entry};
        my $expected
            = abs_path( File::Spec->catfile( $package_root, @{$parts} ) );
        my $actual = abs_path( $config->{$key} // q{} );
        die "Prima::Config $key does not resolve inside this package\n"
            unless defined $expected
            && defined $actual
            && lc($actual) eq lc($expected);
    }
    for my $relative (
        qw(bin/tcl91.dll bin/tcl9tk91.dll bin/zlib1.dll bin/libtommath.dll
        bin/tclsh91.exe bin/wish91.exe
        lib/libtcl9.1.0.zip lib/libtk9.1.0.zip lib/tk9.1/pkgIndex.tcl
        site/native/tcltk/include/tcl.h
        site/native/tcltk/lib/tcl91.lib
        site/native/tcltk/lib/tcl9tk91.lib
        site/lib/auto/Prima/gif.lib)
        )
    {
        my $path
            = File::Spec->catfile( $package_root, split m{/}x, $relative );
        die "Missing GUI runtime or SDK file $path\n" unless -s $path;
    }
    {
        local $ENV{TCL_LIBRARY} = undef;
        local $ENV{TK_LIBRARY}  = undef;
        local $ENV{TCLLIBPATH}  = undef;
        require Tcl;
        my $interpreter = Tcl->new();
        $interpreter->Init();
        my $version = $interpreter->Eval('info patchlevel');
        die "Bundled Tcl version is $version, expected 9.1.0\n"
            unless $version eq '9.1.0';
        my $library = $interpreter->Eval('info library');
        die "Bundled Tcl did not find its core script library\n"
            unless defined $library
            && $library =~ m{\A//zipfs:/lib/tcl/tcl_library\z}ix;
        my $tk_versions
            = $interpreter->Eval(
            q{set unknown [package unknown]; {*}$unknown Tk 0; package versions Tk}
            );
        die "Bundled Tcl did not discover Tk 9.1.0 by default\n"
            unless $tk_versions =~ m{(?:\A|\s)9\.1\.0(?:\s|\z)}x;
    }
    return;
}

sub verify_pdl {
    PDL->import;
    my $vector = PDL->pdl( 1, 2, 3 );
    die "Bundled PDL vector calculation failed\n" unless $vector->sum == 6;
    my $complex = PDL->pdl( [3] )->czip( PDL->pdl( [4] ) );
    my $square  = $complex**2;
    assert_close( $square->re->sclr, -7, 'complex multiplication real' );
    assert_close( $square->im->sclr, 24, 'complex multiplication imaginary' );
    my $sine = $complex->sin;
    assert_close( $sine->re->sclr, 3.85373803791938, 'complex sine real' );
    assert_close( $sine->im->sclr, -27.0168132580039,
        'complex sine imaginary' );
    my $square_root = $complex->sqrt;
    assert_close( $square_root->re->sclr, 2, 'complex square root real' );
    assert_close( $square_root->im->sclr, 1,
        'complex square root imaginary' );
    assert_close( $complex->abs->sclr, 5, 'complex magnitude' );
    my $tangent = $complex->tan;
    assert_close( $tangent->re->sclr, -0.000187346204629478,
        'complex tangent real' );
    assert_close( $tangent->im->sclr, 0.999355987381473,
        'complex tangent imaginary' );
    my $arc_cosine = $complex->acos;
    assert_close( $arc_cosine->re->sclr, 0.93681246115572,
        'complex arc cosine real' );
    assert_close( $arc_cosine->im->sclr, -2.30550903124348,
        'complex arc cosine imaginary' );
    return;
}

sub verify_nytprof_zlib {
    require Devel::NYTProf::Data;
    require Devel::NYTProf::ReadStream;

    my $old_dir  = getcwd();
    my $temp_dir = tempdir( CLEANUP => 1 );
    chdir $temp_dir
        or die "Cannot enter NYTProf test directory $temp_dir: $!\n";

    local $ENV{NYTPROF} = 'file=nytprof-zlib-smoke.out:compress=6:start=init';
    local $ENV{PERL5LIB} = undef;

    open my $workload, '>', 'workload.pl'
        or die "Cannot create NYTProf workload: $!\n";
    print {$workload}
        'my $sum = 0; $sum += $_ for 1 .. 1000; die 1 unless $sum == 500500;',
        "\n";
    close $workload or die "Cannot close NYTProf workload: $!\n";

    my $status = system $^X, '-d:NYTProf', 'workload.pl';
    die "Profiled Perl failed with status $status\n" if $status != 0;

    my ( $compressed, $after_compression ) = ( 0, 0 );
    Devel::NYTProf::ReadStream::for_chunks(
        sub {
            my ($tag) = @_;
            $compressed        = 1 if $tag eq 'START_DEFLATE';
            $after_compression = 1 if $compressed && $tag eq 'PID_START';
        },
        filename => 'nytprof-zlib-smoke.out',
        quiet    => 1,
    );
    die "NYTProf did not write a compressed profile section\n"
        unless $compressed;
    die "NYTProf could not read compressed profile data\n"
        unless $after_compression;

    my $profile = Devel::NYTProf::Data->new(
        { filename => 'nytprof-zlib-smoke.out', quiet => 1 } );
    my @files = $profile->all_fileinfos;
    die "NYTProf compressed profile has no file data\n" unless @files;

    chdir $old_dir or die "Cannot return to $old_dir: $!\n";
    return;
}

sub assert_close {
    my ( $actual, $expected, $label ) = @_;
    die "Bundled PDL $label failed: $actual\n"
        if abs( $actual - $expected ) >= 1e-9;
    return;
}

1;
