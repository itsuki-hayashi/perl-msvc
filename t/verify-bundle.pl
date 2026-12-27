package main;

use strict;
use warnings;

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
require Test2::Suite;
require Getopt::Long;
require Type::Tiny;
{
    local $ENV{NYTPROF} = 'start=no';
    require Devel::NYTProf;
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

sub assert_close {
    my ( $actual, $expected, $label ) = @_;
    die "Bundled PDL $label failed: $actual\n"
        if abs( $actual - $expected ) >= 1e-9;
    return;
}

1;
