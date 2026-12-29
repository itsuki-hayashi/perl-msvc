package main;

use strict;
use warnings;
use Carp    qw(croak);
use English qw(-no_match_vars);
sub BUNDLE_PROBE_VALUE ()            { return 42; }
sub COMPRESSION_LEVEL ()             { return 6; }
sub GUI_IMAGE_DIMENSION ()           { return 3; }
sub PRIME_PROBE ()                   { return 97; }
sub STRAWBERRY_DISTRIBUTION_COUNT () { return 441; }
sub GUI_DISTRIBUTION_COUNT ()        { return 4; }
sub COMPLEX_REAL_INPUT ()            { return 3; }
sub COMPLEX_IMAGINARY_INPUT ()       { return 4; }
sub COMPLEX_SQUARE_REAL ()           { return -7; }
sub COMPLEX_SQUARE_IMAGINARY ()      { return 24; }
sub COMPLEX_SINE_REAL ()             { return 3.85373803791938; }
sub COMPLEX_SINE_IMAGINARY ()        { return -27.0168132580039; }
sub COMPLEX_MAGNITUDE ()             { return 5; }
sub COMPLEX_TANGENT_REAL ()          { return -0.000187346204629478; }
sub COMPLEX_TANGENT_IMAGINARY ()     { return 0.999355987381473; }
sub COMPLEX_ARCCOS_REAL ()           { return 0.93681246115572; }
sub COMPLEX_ARCCOS_IMAGINARY ()      { return -2.30550903124348; }
sub COMPLEX_TOLERANCE ()             { return 1e-9; }
sub DOLLAR_SIGN ()                   { return q{$}; }
our $VERSION = '0.1.0';
use Cwd            qw(abs_path getcwd);
use File::Basename qw(dirname);
use File::Spec     ();
use File::Temp     qw(tempdir);
use IPC::Open2     qw(open2);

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
    if ( Devel::NYTProf::Constants::NYTP_DEFAULT_COMPRESSION()
        != COMPRESSION_LEVEL
        || Devel::NYTProf::Constants::NYTP_ZLIB_VERSION() eq '0' )
    {
        die "Devel::NYTProf has no zlib compression support\n";
    }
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
require Catalyst::Devel;
require Catalyst::Helper;
require Catalyst::Model::Adaptor;
require Catalyst::View::TT;
require Catalyst::View::Email;
require Catalyst::Controller::ActionRole;
require CatalystX::Component::Traits;
require Catalyst::Action::REST;
require Catalyst::Component::InstancePerContext;
require Catalyst::Plugin::Authentication;
require Catalyst::Authentication::Credential::HTTP;
require Catalyst::ActionRole::ACL;
require Catalyst::Plugin::I18N;
require Catalyst::Plugin::StackTrace;
require CatalystX::LeakChecker;
require Rose::DB;
require Rose::DB::Object;
require IO::Async;
require Future;
require FFI::Platypus;
require XML::Parser;
require GD;
require Imager;
require Imager::Font::W32;
require Math::Prime::Util::GMP;
require Math::BigInt::GMP;

verify_b_c();
verify_pdl();
verify_perldl();
verify_catalyst_devel();
verify_rose_db_object();
verify_nytprof_zlib();

my $term = Term::ReadLine->new('Perl MSVC bundle test');
if ( !( $term->ReadLine eq 'Term::ReadLine::Gnu' ) ) {
    die "GNU ReadLine backend unavailable\n";
}

my $database = DBI->connect( 'dbi:SQLite:dbname=:memory:', q{}, q{},
    { RaiseError => 1, AutoCommit => 1 } );
if ( !($database) ) {
    die "Cannot open the bundled SQLite driver\n";
}
$database->do('CREATE TABLE bundle_probe (value INTEGER NOT NULL)');
$database->do('INSERT INTO bundle_probe (value) VALUES (42)');
my ($value) = $database->selectrow_array('SELECT value FROM bundle_probe');
if ( !( defined $value && $value == BUNDLE_PROBE_VALUE ) ) {
    die "Bundled SQLite query failed\n";
}
$database->disconnect;

my $template = Template->new;
my $rendered = q{};
$template->process( \q{Hello [% name %]}, { name => 'Perl' }, \$rendered )
    or die 'Bundled Template Toolkit failed: ' . $template->error . "\n";
if ( !( $rendered eq 'Hello Perl' ) ) {
    die "Bundled Template Toolkit returned unexpected output\n";
}

my $yaml = YAML::Load( YAML::Dump( { value => BUNDLE_PROBE_VALUE } ) );
if ( !( ref $yaml eq 'HASH' && $yaml->{value} == BUNDLE_PROBE_VALUE ) ) {
    die "Bundled YAML round trip failed\n";
}

my $json = JSON::XS::decode_json(
    JSON::XS::encode_json( { value => BUNDLE_PROBE_VALUE } ) );
if ( !( ref $json eq 'HASH' && $json->{value} == BUNDLE_PROBE_VALUE ) ) {
    die "Bundled JSON::XS round trip failed\n";
}

verify_graphics_and_math();

my $cache = CHI->new( driver => 'Memory', datastore => {} );
$cache->set( bundle_probe => BUNDLE_PROBE_VALUE );
if ( !( $cache->get('bundle_probe') == BUNDLE_PROBE_VALUE ) ) {
    die "Bundled CHI memory cache failed\n";
}

if ( !( Future->done(BUNDLE_PROBE_VALUE)->get == BUNDLE_PROBE_VALUE ) ) {
    die "Bundled Future completion failed\n";
}

my $event = AnyEvent->condvar;
$event->send(BUNDLE_PROBE_VALUE);
if ( !( $event->recv == BUNDLE_PROBE_VALUE ) ) {
    die "Bundled AnyEvent condition variable failed\n";
}

my $ffi = FFI::Platypus->new( api => 2, lib => 'kernel32.dll' );
my $process_id
    = $ffi->function( 'GetCurrentProcessId', [] => 'uint32' )->call;
if ( !($process_id) ) {
    die "Bundled FFI::Platypus call failed\n";
}

my $xml_parser = XML::Parser->new;
$xml_parser->parse('<root><value>42</value></root>');

verify_target_distributions();
verify_gui_paths();

print "Bundled modules and local smoke checks passed\n"
    or croak 'Cannot print: ' . $OS_ERROR;

sub verify_rose_db_object {
    my $directory = tempdir( CLEANUP => 1 );
    my $database_file
        = File::Spec->catfile( $directory, 'rose-probe.sqlite' );
    Rose::DB->register_db(
        domain   => 'perl_msvc_probe',
        type     => 'main',
        driver   => 'sqlite',
        database => $database_file,
    );
    Rose::DB->default_domain('perl_msvc_probe');
    Rose::DB->default_type('main');
    my $rose_db = Rose::DB->new(
        domain => 'perl_msvc_probe',
        type   => 'main',
    );
    $rose_db->dbh->do(
        'CREATE TABLE bundle_probe (id INTEGER PRIMARY KEY, value INTEGER NOT NULL)'
    );

    @PerlMsvc::RoseProbe::ISA = ('Rose::DB::Object');
    PerlMsvc::RoseProbe->meta->setup(
        table   => 'bundle_probe',
        columns =>
            [ id => { type => 'integer' }, value => { type => 'integer' } ],
        pk_columns => 'id',
    );
    my $rose_object = PerlMsvc::RoseProbe->new(
        db    => $rose_db,
        id    => 1,
        value => BUNDLE_PROBE_VALUE,
    );
    $rose_object->save;
    my $loaded = PerlMsvc::RoseProbe->new( db => $rose_db, id => 1 );
    $loaded->load;

    if ( !( $loaded->value == BUNDLE_PROBE_VALUE ) ) {
        die "Bundled Rose::DB::Object SQLite query failed\n";
    }
    $rose_db->disconnect;
    return;
}

sub verify_b_c {
    require B::C;
    require B::Flags;
    require Opcodes;
    if ( !( B::C->VERSION() eq '1.58' ) ) {
        die "Wrong bundled B::C version\n";
    }
    return;
}

sub verify_graphics_and_math {
    my $image = GD::Image->new( GUI_IMAGE_DIMENSION, GUI_IMAGE_DIMENSION );
    if ( !($image) ) {
        die "Bundled GD image creation failed\n";
    }
    my $gif = $image->gif;
    if (
        !( defined $gif && substr( $gif, 0, GUI_IMAGE_DIMENSION ) eq 'GIF' ) )
    {
        die "Bundled GD GIF encoding failed\n";
    }

    if ( !( Math::Prime::Util::GMP::is_prime(PRIME_PROBE) ) ) {
        die "Bundled GMP prime calculation failed\n";
    }
    return;
}

sub verify_target_distributions {
    my $package_root = dirname( dirname($EXECUTABLE_NAME) );
    my $source_root  = dirname( dirname(__FILE__) );
    my $test         = File::Spec->catfile( dirname(__FILE__),
        'verify-target-modules.pl' );
    if ( !( -f $test ) ) {
        die "Missing target distribution verification script: $test\n";
    }
    for my $inventory (
        [ 'strawberry-5.42-target.json', STRAWBERRY_DISTRIBUTION_COUNT ],
        [ 'gui-target.json',             GUI_DISTRIBUTION_COUNT ] )
    {
        my ( $name, $count ) = @{$inventory};
        my $manifest = File::Spec->catfile( $source_root, $name );
        my $status   = system $EXECUTABLE_NAME, $test, '--prefix',
            $package_root,
            '--manifest', $manifest, '--count', $count;
        if ( !( $status == 0 ) ) {
            die "$name verification failed with status $status\n";
        }
    }
    return;
}

sub verify_gui_paths {
    my $package_root = dirname( dirname($EXECUTABLE_NAME) );
    require Prima::Config;
    my $config = *{ \*Prima::Config::Config }{HASH};
    if ( *{ \*Prima::Config::Config }{HASH}->{platform} ne 'win32' ) {
        die "Bundled Prima configuration is not for Windows\n";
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
        if (!(     defined $expected
                && defined $actual
                && lc($actual) eq lc $expected
            )
            )
        {
            die "Prima::Config $key does not resolve inside this package\n";
        }
    }
    for my $relative (
        qw(site/native/tcltk/bin/tcl91.dll site/native/tcltk/bin/tcl9tk91.dll
        site/native/tcltk/bin/zlib1.dll site/native/tcltk/bin/libtommath.dll
        site/native/tcltk/bin/tclsh91.exe site/native/tcltk/bin/wish91.exe
        lib/libtcl9.1.0.zip lib/libtk9.1.0.zip lib/tk9.1/pkgIndex.tcl
        site/native/tcltk/include/tcl.h
        site/native/tcltk/lib/tcl91.lib
        site/native/tcltk/lib/tcl9tk91.lib
        site/lib/auto/Prima/gif.lib)
        )
    {
        my $path
            = File::Spec->catfile( $package_root, split m{/}xms, $relative );

        if ( !( -s $path ) ) {
            die "Missing GUI runtime or SDK file $path\n";
        }
    }
    my $public_bin = File::Spec->catdir( $package_root, 'bin' );
    opendir my $bin_handle, $public_bin
        or die "Cannot read public bin directory $public_bin: $OS_ERROR\n";
    my @public_names = readdir $bin_handle;
    closedir $bin_handle
        or die "Cannot close public bin directory $public_bin: $OS_ERROR\n";
    for my $name (@public_names) {
        if ( $name =~ m{[.]dll\z}ixms && $name !~ m{\Aperl544[.]dll\z}ixms ) {
            die "Unexpected DLL on public PATH: $public_bin/$name\n";
        }
    }
    {
        local $ENV{TCL_LIBRARY} = undef;
        local $ENV{TK_LIBRARY}  = undef;
        local $ENV{TCLLIBPATH}  = undef;
        require Tcl;
        my $interpreter = Tcl->new();
        $interpreter->Init();
        my $version = $interpreter->Eval('info patchlevel');
        if ( !( $version eq '9.1.0' ) ) {
            die "Bundled Tcl version is $version, expected 9.1.0\n";
        }
        my $library = $interpreter->Eval('info library');
        if (!(  defined $library
                && lc($library) eq '//zipfs:/lib/tcl/tcl_library'
            )
            )
        {
            die "Bundled Tcl did not find its core script library\n";
        }
        my $tk_versions
            = $interpreter->Eval( q<set unknown [package unknown]; {*}>
                . DOLLAR_SIGN
                . q{unknown Tk 0; package versions Tk} );
        if ( !( $tk_versions =~ m{(?:\A|\s)9[.]1[.]0(?:\s|\z)}xms ) ) {
            die "Bundled Tcl did not discover Tk 9.1.0 by default\n";
        }
    }
    return;
}

sub verify_pdl {
    PDL->import;
    my $vector = PDL->pdl( 1, 2, GUI_IMAGE_DIMENSION );
    if ( !( $vector->sum == COMPRESSION_LEVEL ) ) {
        die "Bundled PDL vector calculation failed\n";
    }
    my $complex = PDL->pdl( [COMPLEX_REAL_INPUT] )
        ->czip( PDL->pdl( [COMPLEX_IMAGINARY_INPUT] ) );
    my $square = $complex**2;
    assert_close( $square->re->sclr, COMPLEX_SQUARE_REAL,
        'complex multiplication real' );
    assert_close( $square->im->sclr, COMPLEX_SQUARE_IMAGINARY,
        'complex multiplication imaginary' );
    my $sine = $complex->sin;
    assert_close( $sine->re->sclr, COMPLEX_SINE_REAL, 'complex sine real' );
    assert_close( $sine->im->sclr, COMPLEX_SINE_IMAGINARY,
        'complex sine imaginary' );
    my $square_root = $complex->sqrt;
    assert_close( $square_root->re->sclr, 2, 'complex square root real' );
    assert_close( $square_root->im->sclr, 1,
        'complex square root imaginary' );
    assert_close( $complex->abs->sclr, COMPLEX_MAGNITUDE,
        'complex magnitude' );
    my $tangent = $complex->tan;
    assert_close( $tangent->re->sclr, COMPLEX_TANGENT_REAL,
        'complex tangent real' );
    assert_close( $tangent->im->sclr, COMPLEX_TANGENT_IMAGINARY,
        'complex tangent imaginary' );
    my $arc_cosine = $complex->acos;
    assert_close( $arc_cosine->re->sclr, COMPLEX_ARCCOS_REAL,
        'complex arc cosine real' );
    assert_close( $arc_cosine->im->sclr, COMPLEX_ARCCOS_IMAGINARY,
        'complex arc cosine imaginary' );
    return;
}

sub verify_perldl {
    my $bin    = File::Spec->catdir( dirname($EXECUTABLE_NAME) );
    my $script = File::Spec->catfile( $bin, 'perldl.bat' );
    if ( !( -s $script ) ) {
        die "Missing bundled PDL shell $script\n";
    }
    my $pid
        = open2( my $read, my $write, $EXECUTABLE_NAME, '-x', '-S', $script );
    print {$write} "exit\n"
        or die "Cannot send exit to PDL shell: $OS_ERROR\n";
    close $write or die "Cannot close PDL shell input: $OS_ERROR\n";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $output = <$read>;
    close $read or die "Cannot close PDL shell output: $OS_ERROR\n";
    waitpid $pid, 0;

    if (   $CHILD_ERROR != 0
        || $output !~ m{Reading[ ]PDL/default[.]perldlrc[.][.][.]}xms
        || $output !~ m{Loaded[ ]PDL[ ]v2[.]106}xms )
    {
        die
            "Bundled PDL shell did not load its default startup file (status $CHILD_ERROR): $output\n";
    }
    return;
}

sub verify_catalyst_devel {
    my $launcher
        = File::Spec->catfile( dirname($EXECUTABLE_NAME), 'catalyst.bat' );
    if ( !( -s $launcher ) ) {
        die "Missing Catalyst development launcher $launcher\n";
    }
    my $before = getcwd();
    my $temp   = tempdir( CLEANUP => 1 );
    chdir $temp
        or die "Cannot enter Catalyst test directory $temp: $OS_ERROR\n";
    my $status = system {$launcher} $launcher, 'ProbeApp';
    chdir $before
        or die "Cannot return from Catalyst test directory: $OS_ERROR\n";
    my $helper = File::Spec->catfile( $temp, 'ProbeApp',
        'script', 'probeapp_create.pl' );
    if ( $status != 0 || !( -s $helper ) ) {
        die "Bundled Catalyst tools could not generate an application\n";
    }
    return;
}

sub verify_nytprof_zlib {
    require Devel::NYTProf::Data;
    require Devel::NYTProf::ReadStream;

    my $old_dir  = getcwd();
    my $temp_dir = tempdir( CLEANUP => 1 );
    chdir $temp_dir
        or die "Cannot enter NYTProf test directory $temp_dir: $OS_ERROR\n";

    local $ENV{NYTPROF} = 'file=nytprof-zlib-smoke.out:compress=6:start=init';
    local $ENV{PERL5LIB} = undef;

    my $workload_script
        = q{my }
        . DOLLAR_SIGN
        . q{sum = 0; }
        . DOLLAR_SIGN
        . q{sum += }
        . DOLLAR_SIGN
        . q{_ for 1 .. 1000; die 1 unless }
        . DOLLAR_SIGN
        . q{sum == 500500;} . "\n";
    open my $workload, q{>}, 'workload.pl'
        or die "Cannot create NYTProf workload: $OS_ERROR\n";
    print {$workload} $workload_script
        or croak 'Cannot print: ' . $OS_ERROR;
    close $workload or die "Cannot close NYTProf workload: $OS_ERROR\n";

    my $status = system $EXECUTABLE_NAME, '-d:NYTProf', 'workload.pl';
    if ( $status != 0 ) {
        die "Profiled Perl failed with status $status\n";
    }

    my ( $compressed, $after_compression ) = ( 0, 0 );
    Devel::NYTProf::ReadStream::for_chunks(
        sub {
            my ($tag) = @ARG;
            if ( $tag eq 'START_DEFLATE' ) {
                $compressed = 1;
            }
            if ( $compressed && $tag eq 'PID_START' ) {
                $after_compression = 1;
            }
        },
        filename => 'nytprof-zlib-smoke.out',
        quiet    => 1,
    );
    if ( !($compressed) ) {
        die "NYTProf did not write a compressed profile section\n";
    }
    if ( !($after_compression) ) {
        die "NYTProf could not read compressed profile data\n";
    }

    my $profile = Devel::NYTProf::Data->new(
        { filename => 'nytprof-zlib-smoke.out', quiet => 1 } );
    my @files = $profile->all_fileinfos;
    if ( !(@files) ) {
        die "NYTProf compressed profile has no file data\n";
    }

    chdir $old_dir or die "Cannot return to $old_dir: $OS_ERROR\n";
    return;
}

sub assert_close {
    my ( $actual, $expected, $label ) = @ARG;
    if ( abs( $actual - $expected ) >= COMPLEX_TOLERANCE ) {
        die "Bundled PDL $label failed: $actual\n";
    }
    return;
}

1;
