package main;

use strict;
use warnings;
use Carp    qw(croak);
use English qw(-no_match_vars);
sub EXPECTED_DISTRIBUTION_COUNT () { return 441; }
sub MODULE_LOAD_EXIT_CODE ()       { return 23; }
sub PROCESS_EXIT_SHIFT ()          { return 8; }
sub SYSTEM_CALL_FAILURE ()         { return -1; }
our $VERSION = '0.1.0';
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Spec     ();
use Getopt::Long   qw(GetOptions);
use JSON::PP       qw(decode_json);

main();

sub main {
    my ( $prefix, $manifest_file );
    my $count = EXPECTED_DISTRIBUTION_COUNT;
    GetOptions(
        'prefix=s'   => \$prefix,
        'manifest=s' => \$manifest_file,
        'count=i'    => \$count,
        )
        or die
        "Usage: perl t/verify-target-modules.pl --prefix DIR --manifest FILE [--count N]\n";
    if ( @ARGV || !defined $prefix || !defined $manifest_file || $count < 1 )
    {
        die
            "Usage: perl t/verify-target-modules.pl --prefix DIR --manifest FILE [--count N]\n";
    }

    my $package_root = abs_path($prefix)
        or die "Cannot resolve package root $prefix: $OS_ERROR\n";
    if ( !( -d $package_root ) ) {
        die "Package root is not a directory: $package_root\n";
    }
    my $distributions = read_manifest( $manifest_file, $count );
    my ( $loads, $missing )
        = check_entries( root => $package_root, entries => $distributions );
    if ( @{$missing} ) {
        die 'Missing target distribution evidence ('
            . @{$missing} . "):\n"
            . join( "\n", @{$missing} ) . "\n";
    }

    my $failed = check_loads($loads);
    if ( @{$failed} ) {
        die 'Target distribution load failures ('
            . @{$failed} . "):\n"
            . join( "\n", @{$failed} ) . "\n";
    }
    print 'Verified ', scalar @{$distributions},
        " target distribution modules and scripts\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    return;
}

sub read_manifest {
    my ( $manifest_file, $count ) = @ARG;
    open my $manifest_fh, '<:raw', $manifest_file
        or die
        "Cannot read target distribution manifest $manifest_file: $OS_ERROR\n";
    my $body;
    {
        local $INPUT_RECORD_SEPARATOR = undef;
        $body = <$manifest_fh>;
    }
    close $manifest_fh
        or die
        "Cannot close target distribution manifest $manifest_file: $OS_ERROR\n";
    my $manifest = eval { decode_json($body) };
    if ($EVAL_ERROR) {
        die
            "Invalid target distribution manifest $manifest_file: $EVAL_ERROR\n";
    }
    if ( !( ref $manifest eq 'HASH' ) ) {
        die "Invalid target distribution manifest structure\n";
    }
    if ( !( $manifest->{schema} == 1 ) ) {
        die "Unsupported target distribution manifest schema\n";
    }
    my $distributions = $manifest->{distributions};
    if ( !( ref $distributions eq 'ARRAY' && @{$distributions} == $count ) ) {
        die "Target distribution manifest must contain $count entries\n";
    }
    return $distributions;
}

sub check_entries {
    my (%arg) = @ARG;
    my ( @missing, @loads );
    my %seen;
    for my $index ( 0 .. $#{ $arg{entries} } ) {
        my $entry = $arg{entries}[$index];
        if ( !( ref $entry eq 'HASH' ) ) {
            die "Invalid target distribution entry at index $index\n";
        }
        my $id   = $entry->{id};
        my $name = $entry->{name};
        if ( !( defined $id && $id =~ /\A\d+\z/xms && $id == $index + 1 ) ) {
            die "Invalid target distribution ID at index $index\n";
        }
        if (!(  defined $name
                && $name =~ /\A[[:alnum:]][[:alnum:]_.+-]*\z/xms
            )
            )
        {
            die "Invalid target distribution name at ID $id\n";
        }
        if ( $seen{$name}++ ) {
            die "Duplicate target distribution $name\n";
        }
        my $module = $entry->{module};
        my $script = $entry->{script};
        if ( !( defined $module || defined $script ) ) {
            die "Target distribution $name needs a module or script\n";
        }

        my @missing_files;
        if ( defined $module ) {
            my ( $load, $missing_file )
                = check_module( $arg{root}, $id, $name, $module );
            if ( defined $load ) {
                push @loads, $load;
            }
            if ( defined $missing_file ) {
                push @missing_files, $missing_file;
            }
        }
        if ( defined $script ) {
            if ( !( $script =~ /\A[[:alnum:]][[:alnum:]_.+-]*\z/xms ) ) {
                die "Invalid representative script for $name\n";
            }
            my $path = File::Spec->catfile( $arg{root}, 'bin', $script );
            if ( !( -s $path ) ) {
                push @missing_files, "bin/$script";
            }
        }
        if (@missing_files) {
            push @missing,
                "$id. $name (" . join( q{, }, @missing_files ) . q{)};
        }
    }
    return \@loads, \@missing;
}

sub check_module {
    my ( $root, $id, $name, $module ) = @ARG;
    if ( !( $module =~ /\A[[:alpha:]_]\w*(?:::[[:alpha:]_]\w*)*\z/xms ) ) {
        die "Invalid representative module for $name\n";
    }
    my @parts = split /::/xms, $module;
    $parts[-1] .= '.pm';
    my $relative   = join q{/}, @parts;
    my @candidates = (
        File::Spec->catfile( $root, 'lib',    @parts ),
        File::Spec->catfile( $root, 'site',   'lib', @parts ),
        File::Spec->catfile( $root, 'vendor', 'lib', @parts ),
    );
    my @found = grep { -s $ARG } @candidates;
    if ( !(@found) ) {
        return ( undef, $relative );
    }
    return ( [ $id, $name, $relative, \@found ], undef );
}

sub check_loads {
    my ($loads) = @ARG;
    my @failed;
    my $check = File::Spec->catfile( dirname(__FILE__),
        'verify-target-module-load.pl' );
    if ( !( -f $check ) ) {
        die "Missing module load check script: $check\n";
    }
    for my $load ( @{$loads} ) {
        my ( $id, $name, $module_file, $found ) = @{$load};
        my $status = system {$EXECUTABLE_NAME} $EXECUTABLE_NAME, $check,
            $module_file, @{$found};
        my $reason
            = $status == SYSTEM_CALL_FAILURE
            ? "could not start target Perl: $OS_ERROR"
            : 'exit ' . ( $status >> PROCESS_EXIT_SHIFT );
        if ( $status == SYSTEM_CALL_FAILURE
            || ( $status >> PROCESS_EXIT_SHIFT ) != MODULE_LOAD_EXIT_CODE )
        {
            push @failed, "$id. $name: $reason";
        }
    }
    return \@failed;
}

1;
