package PerlMsvc::Build::Package;
use strict;
use warnings;
use Carp           qw(croak);
use Digest::SHA    ();
use File::Basename qw(dirname);
use File::Find     qw(find);
use File::Path     qw(make_path);
use File::Spec;
use IO::Compress::Zip     qw($ZipError);
use Exporter              qw(import);
use PerlMsvc::Build::Util qw(run_in write_file);
our @EXPORT_OK = qw(package_archive build_msi);

sub package_archive {
    my ( $stage, $zip ) = @_;
    create_zip( $stage, $zip );
    open my $fh, '<:raw', $zip or croak "Cannot read $zip: $!";
    my $sha = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh;
    print "ZIP: $zip\nSHA-256: $sha\n";
    return;
}

sub build_msi {
    my ( $root, $out, $stage ) = @_;
    my $perl = File::Spec->catfile( $stage, 'bin', 'perl.exe' );
    die "Build Perl core before the MSI: missing $perl\n" unless -f $perl;
    my $wix = $ENV{WIX_EXE}
        // 'C:\\Program Files\\WiX Toolset v7.0\\bin\\wix.exe';
    die "WiX v7 is unavailable: $wix\n" unless -f $wix;
    my $installer = File::Spec->catdir( $out, 'installer' );
    make_path($installer);
    my $license = File::Spec->catfile( $installer, 'Perl-license.rtf' );
    write_license_rtf( $stage, $license );
    my $source_file
        = File::Spec->catfile( $root, 'installer', 'wix', 'PerlMsvc.wxs' );
    my $msi = File::Spec->catfile( $out, 'perl-msvc-5.44.0-x64.msi' );
    my $candidate
        = File::Spec->catfile( $installer, "perl-msvc-5.44.0-x64-$$.msi" );
    run_in(
        $root,                  $wix,
        'build',                '-arch',
        'x64',                  '-culture',
        'en-US',                '-ext',
        'WixToolset.UI.wixext', '-d',
        "Stage=$stage",         '-d',
        "LicenseRtf=$license",  '-pdbtype',
        'none',                 '-o',
        $candidate,             $source_file
    );
    run_in( $root, $wix, 'msi', 'validate', $candidate );
    my $previous = "$msi.previous";

    if ( -f $previous ) {
        unlink $previous or croak "Cannot remove $previous: $!";
    }
    if ( -f $msi ) {
        rename $msi, $previous or croak "Cannot preserve $msi: $!";
    }
    unless ( rename $candidate, $msi ) {
        my $error = $!;
        rename $previous, $msi if -f $previous;
        croak "Cannot publish $msi: $error";
    }
    if ( -f $previous ) {
        unlink $previous or croak "Cannot remove $previous: $!";
    }
    print "MSI: $msi\n";
    return;
}

sub write_license_rtf {
    my ( $stage, $path ) = @_;
    my $rtf
        = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Courier New;}}\\f0\\fs18\n";
    for my $name (qw(Artistic Copying)) {
        my $file = File::Spec->catfile( $stage, $name );
        open my $fh, '<:raw', $file or croak "Cannot read $file: $!";
        local $/ = undef;
        my $body = <$fh>;
        close $fh or croak "Cannot close $file: $!";
        $body =~ s/([^\x09\x0A\x0D\x20-\x7E])/?/gx;
        $body =~ s/([\\{}])/\\$1/gx;
        $body =~ s/\r?\n/\\par\n/gx;
        $rtf .= "$name\\par\n$body\\par\\par\n";
    }
    write_file( $path, $rtf . "}\n" );
    return;
}

sub create_zip {
    my ( $from, $file ) = @_;
    my @files;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                push @files, $File::Find::name if -f $File::Find::name;
            }
        },
        $from
    );
    @files = sort @files;
    die "Nothing to package\n" unless @files;
    my $zipper;
    for my $path (@files) {
        my $name = File::Spec->abs2rel( $path, dirname($from) );
        $name =~ tr|\\|/|;
        if ( !$zipper ) {
            $zipper = IO::Compress::Zip->new( $file, Name => $name )
                or croak "Cannot create ZIP: $ZipError\n";
        }
        else {
            $zipper->newStream( Name => $name )
                or croak "Cannot add $name: $ZipError\n";
        }
        open my $input, '<:raw', $path or croak "Cannot read $path: $!";
        my $buffer;
        while ( read( $input, $buffer, 65536 ) ) {
            $zipper->print($buffer)
                or croak "Cannot write $name: $ZipError\n";
        }
        close $input;
    }
    $zipper->close or croak "Cannot finish ZIP: $ZipError\n";
    return;
}
1;
