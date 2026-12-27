package main;

use strict;
use warnings;
use English qw(-no_match_vars);
sub MODULE_LOAD_EXIT_CODE () { return 23; }
our $VERSION = '0.1.0';
use Cwd        qw(abs_path);
use File::Spec ();

my ( $module_file, @expected_files ) = @ARGV;
if ( !( defined $module_file && @expected_files ) ) {
    die
        "Usage: perl t/verify-target-module-load.pl MODULE.pm EXPECTED_FILE...\n";
}
my %expected
    = map { lc( File::Spec->canonpath( abs_path($ARG) ) ) => 1 }
    @expected_files;

require $module_file;
my $loaded_file = $INC{$module_file};
my $loaded_path = defined $loaded_file ? abs_path($loaded_file) : undef;
if (!(  defined $loaded_path
        && $expected{ lc File::Spec->canonpath($loaded_path) }
    )
    )
{
    die 'Loaded outside package: ' . ( $loaded_file // '(unknown)' ) . "\n";
}

if ( defined $loaded_path ) {
    exit MODULE_LOAD_EXIT_CODE;
}

1;
