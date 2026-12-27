package PerlMsvc::Build::Util;
use strict;
use warnings;
use Carp           qw(croak);
use Cwd            qw(getcwd);
use File::Basename qw(dirname);
use File::Compare  qw(compare);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path);
use File::Spec;
use Exporter qw(import);
our @EXPORT_OK = qw(run_in capture copy_tree replace_once write_file);

sub run_in {
    my ( $dir, @cmd ) = @_;
    my $before = getcwd();
    chdir $dir or croak "Cannot enter $dir: $!";
    print '+ ', join( ' ', @cmd ), "\n";
    my $status = system { $cmd[0] } @cmd;
    chdir $before or croak "Cannot return to $before: $!";
    die "Command failed (exit " . ( $status >> 8 ) . "): @cmd\n"
        if $status != 0;
    return;
}

sub capture {
    my @cmd = @_;
    open my $fh, '-|', @cmd or croak "Cannot run @cmd: $!";
    local $/ = undef;
    my $output = <$fh>;
    close $fh or croak "Command failed: @cmd\n";
    return $output;
}

sub copy_tree {
    my ( $from, $to ) = @_;
    make_path($to);
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $path = $File::Find::name;
                my $rel  = File::Spec->abs2rel( $path, $from );
                return if $rel eq '.';
                if ( $rel =~ /(?:^|[\\\/])\.git(?:[\\\/]|$)/x ) {
                    $File::Find::prune = 1 if -d $path;
                    return;
                }
                my $dest = File::Spec->catfile( $to, $rel );
                if ( -d $path ) { make_path($dest); return; }
                make_path( dirname($dest) );
                return if -f $dest && compare( $path, $dest ) == 0;
                copy( $path, $dest )
                    or croak "Cannot copy $path to $dest: $!";
                my @stat = stat($path);
                utime( $stat[8], $stat[9], $dest );
            }
        },
        $from
    );
    return;
}

sub replace_once {
    my ( $file, $old, $new ) = @_;
    open my $in, '<:raw', $file or croak "Cannot read $file: $!";
    local $/ = undef;
    my $body = <$in>;
    close $in;
    return if index( $body, $new ) >= 0;
    my $count = ( $body =~ s/\Q$old\E/$new/gx );
    die "Expected one source pattern in $file, found $count\n"
        unless $count == 1;
    chmod 0644, $file or croak "Cannot make $file writable: $!";
    write_file( $file, $body );
    return;
}

sub write_file {
    my ( $path, $content ) = @_;
    open my $fh, '>:raw', $path or croak "Cannot write $path: $!";
    print {$fh} $content;
    close $fh or croak "Cannot close $path: $!";
    return;
}

1;
