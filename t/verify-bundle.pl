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

print "Bundled modules and SQLite, Template, YAML checks passed\n";

1;
