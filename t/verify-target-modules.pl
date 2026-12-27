package main;

use strict;
use warnings;
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Spec     ();
use Getopt::Long   qw(GetOptions);
use JSON::PP       qw(decode_json);

main();

sub main {
    my ( $prefix, $manifest_file );
    my $count = 441;
    GetOptions(
        'prefix=s'   => \$prefix,
        'manifest=s' => \$manifest_file,
        'count=i'    => \$count,
        )
        or die
        "Usage: perl t/verify-target-modules.pl --prefix DIR --manifest FILE [--count N]\n";
    die
        "Usage: perl t/verify-target-modules.pl --prefix DIR --manifest FILE [--count N]\n"
        if @ARGV || !defined $prefix || !defined $manifest_file || $count < 1;

    my $package_root = abs_path($prefix)
        or die "Cannot resolve package root $prefix: $!\n";
    die "Package root is not a directory: $package_root\n"
        unless -d $package_root;
    my $distributions = read_manifest( $manifest_file, $count );
    my ( $loads, $missing )
        = check_entries( root => $package_root, entries => $distributions );
    die "Missing target distribution evidence ("
        . @{$missing} . "):\n"
        . join( "\n", @{$missing} ) . "\n"
        if @{$missing};

    my $failed = check_loads($loads);
    die "Target distribution load failures ("
        . @{$failed} . "):\n"
        . join( "\n", @{$failed} ) . "\n"
        if @{$failed};
    print "Verified ", scalar @{$distributions},
        " target distribution modules and scripts\n";
    return;
}

sub read_manifest {
    my ( $manifest_file, $count ) = @_;
    open my $manifest_fh, '<:raw', $manifest_file
        or die
        "Cannot read target distribution manifest $manifest_file: $!\n";
    my $body;
    {
        local $/ = undef;
        $body = <$manifest_fh>;
    }
    close $manifest_fh
        or die
        "Cannot close target distribution manifest $manifest_file: $!\n";
    my $manifest = eval { decode_json($body) };
    die "Invalid target distribution manifest $manifest_file: $@\n"
        if $@;
    die "Invalid target distribution manifest structure\n"
        unless ref $manifest eq 'HASH';
    die "Unsupported target distribution manifest schema\n"
        unless $manifest->{schema} == 1;
    my $distributions = $manifest->{distributions};
    die "Target distribution manifest must contain $count entries\n"
        unless ref $distributions eq 'ARRAY' && @{$distributions} == $count;
    return $distributions;
}

sub check_entries {
    my (%arg) = @_;
    my ( @missing, @loads );
    my %seen;
    for my $index ( 0 .. $#{ $arg{entries} } ) {
        my $entry = $arg{entries}[$index];
        die "Invalid target distribution entry at index $index\n"
            unless ref $entry eq 'HASH';
        my $id   = $entry->{id};
        my $name = $entry->{name};
        die "Invalid target distribution ID at index $index\n"
            unless defined $id && $id =~ /\A\d+\z/x && $id == $index + 1;
        die "Invalid target distribution name at ID $id\n"
            unless defined $name
            && $name =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z/x;
        die "Duplicate target distribution $name\n" if $seen{$name}++;
        my $module = $entry->{module};
        my $script = $entry->{script};
        die "Target distribution $name needs a module or script\n"
            unless defined $module || defined $script;

        my @missing_files;
        if ( defined $module ) {
            my ( $load, $missing_file )
                = check_module( $arg{root}, $id, $name, $module );
            push @loads,         $load         if defined $load;
            push @missing_files, $missing_file if defined $missing_file;
        }
        if ( defined $script ) {
            die "Invalid representative script for $name\n"
                unless $script =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z/x;
            my $path = File::Spec->catfile( $arg{root}, 'bin', $script );
            push @missing_files, "bin/$script" unless -s $path;
        }
        push @missing, "$id. $name (" . join( ', ', @missing_files ) . ')'
            if @missing_files;
    }
    return \@loads, \@missing;
}

sub check_module {
    my ( $root, $id, $name, $module ) = @_;
    die "Invalid representative module for $name\n"
        unless $module =~ /\A[A-Za-z_]\w*(?:::[A-Za-z_]\w*)*\z/x;
    my @parts = split /::/x, $module;
    $parts[-1] .= '.pm';
    my $relative   = join '/', @parts;
    my @candidates = (
        File::Spec->catfile( $root, 'lib',    @parts ),
        File::Spec->catfile( $root, 'site',   'lib', @parts ),
        File::Spec->catfile( $root, 'vendor', 'lib', @parts ),
    );
    my @found = grep { -s $_ } @candidates;
    return ( undef,                              $relative ) unless @found;
    return ( [ $id, $name, $relative, \@found ], undef );
}

sub check_loads {
    my ($loads) = @_;
    my @failed;
    my $check = File::Spec->catfile( dirname(__FILE__),
        'verify-target-module-load.pl' );
    die "Missing module load check script: $check\n" unless -f $check;
    for my $load ( @{$loads} ) {
        my ( $id, $name, $module_file, $found ) = @{$load};
        my $status = system {$^X} $^X, $check, $module_file, @{$found};
        my $reason
            = $status == -1
            ? "could not start target Perl: $!"
            : "exit " . ( $status >> 8 );
        push @failed, "$id. $name: $reason"
            if $status == -1 || ( $status >> 8 ) != 23;
    }
    return \@failed;
}

1;
