package main;

use strict;
use warnings;
use Cwd        qw(getcwd);
use File::Temp qw(tempdir);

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

print "Bundled modules and local smoke checks passed\n";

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
