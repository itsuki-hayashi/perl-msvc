package main;

use strict;
use warnings;
use Cwd        qw(abs_path);
use File::Spec ();

my ( $module_file, @expected_files ) = @ARGV;
die "Usage: perl t/verify-target-module-load.pl MODULE.pm EXPECTED_FILE...\n"
    unless defined $module_file && @expected_files;
my %expected
    = map { lc( File::Spec->canonpath( abs_path($_) ) ) => 1 }
    @expected_files;

require $module_file;
my $loaded_file = $INC{$module_file};
my $loaded_path = defined $loaded_file ? abs_path($loaded_file) : undef;
die "Loaded outside package: " . ( $loaded_file // '(unknown)' ) . "\n"
    unless defined $loaded_path
    && $expected{ lc File::Spec->canonpath($loaded_path) };

## no critic (Modules::RequireEndWithOne) -- The parent requires this exit code as proof of completion.
exit 23;
