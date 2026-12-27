package PerlMsvc::Build::Util;
use strict;
use warnings;
use English qw(-no_match_vars);
sub PROCESS_EXIT_SHIFT () { return 8; }
sub STAT_ATIME_INDEX ()   { return 8; }
sub STAT_MTIME_INDEX ()   { return 9; }
sub WRITABLE_FILE_MODE () { return oct '644'; }
our $VERSION = '0.1.0';
use Carp           qw(croak);
use Cwd            qw(getcwd);
use File::Basename qw(dirname);
use File::Compare  qw(compare);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path);
use File::Spec;
use Exporter qw(import);
our @EXPORT_OK
    = qw(run_in capture copy_tree copy_unzip_entry replace_once write_file);

sub copy_unzip_entry {
    my ( $reader, $output, $archive ) = @ARG;
    my $data;
    while (1) {
        my $size = $reader->read($data);
        if ( $size < 0 ) {
            croak "Cannot read ZIP entry in $archive";
        }
        if ( $size == 0 ) { last; }
        print {$output} $data
            or croak "Cannot write ZIP entry from $archive: $OS_ERROR";
    }
    return;
}

sub run_in {
    my ( $dir, @cmd ) = @ARG;
    my $before = getcwd();
    chdir $dir or croak "Cannot enter $dir: $OS_ERROR";
    print q{+ }, join( q{ }, @cmd ), "\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    my $status = system { $cmd[0] } @cmd;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( $status != 0 ) {
        die 'Command failed (exit '
            . ( $status >> PROCESS_EXIT_SHIFT )
            . "): @cmd\n";
    }
    return;
}

sub capture {
    my @cmd = @ARG;
    open my $fh, q{-|}, @cmd or croak "Cannot run @cmd: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $output = <$fh>;
    close $fh or croak "Command failed: @cmd\n";
    return $output;
}

sub copy_tree {
    my ( $from, $to ) = @ARG;
    make_path($to);
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $path = $File::Find::name;
                my $rel  = File::Spec->abs2rel( $path, $from );
                if ( $rel eq q{.} ) {
                    return;
                }
                if ( $rel =~ /(?:^|[\\\/])[.]git(?:[\\\/]|$)/xms ) {
                    if ( -d $path ) {
                        $File::Find::prune = 1;
                    }
                    return;
                }
                my $dest = File::Spec->catfile( $to, $rel );
                if ( -d $path ) { make_path($dest); return; }
                make_path( dirname($dest) );
                if ( -f $dest && compare( $path, $dest ) == 0 ) {
                    return;
                }
                copy( $path, $dest )
                    or croak "Cannot copy $path to $dest: $OS_ERROR";
                my @stat = stat $path;
                utime $stat[STAT_ATIME_INDEX], $stat[STAT_MTIME_INDEX], $dest;
            }
        },
        $from
    );
    return;
}

sub replace_once {
    my ( $file, $old, $new ) = @ARG;
    open my $in, '<:raw', $file or croak "Cannot read $file: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$in>;
    close $in or croak 'Cannot close file: ' . $OS_ERROR;
    if ( index( $body, $new ) >= 0 ) {
        return;
    }
    my $count = ( $body =~ s/\Q$old\E/$new/gxms );
    if ( !( $count == 1 ) ) {
        die "Expected one source pattern in $file, found $count\n";
    }
    chmod WRITABLE_FILE_MODE, $file
        or croak "Cannot make $file writable: $OS_ERROR";
    write_file( $file, $body );
    return;
}

sub write_file {
    my ( $path, $content ) = @ARG;
    open my $fh, '>:raw', $path or croak "Cannot write $path: $OS_ERROR";
    print {$fh} $content or croak 'Cannot print: ' . $OS_ERROR;
    close $fh            or croak "Cannot close $path: $OS_ERROR";
    return;
}

1;
