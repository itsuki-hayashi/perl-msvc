package PerlMsvc::Build::Package;
use strict;
use warnings;
use English qw(-no_match_vars);
sub COPY_BUFFER_BYTES () { return 65_536; }
sub SHA256_BITS ()       { return 256; }
our $VERSION = '0.1.0';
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
    my ( $stage, $zip ) = @ARG;
    create_zip( $stage, $zip );
    open my $fh, '<:raw', $zip or croak "Cannot read $zip: $OS_ERROR";
    my $sha = Digest::SHA->new(SHA256_BITS)->addfile($fh)->hexdigest;
    close $fh or croak 'Cannot close file: ' . $OS_ERROR;
    print "ZIP: $zip\nSHA-256: $sha\n" or croak 'Cannot print: ' . $OS_ERROR;
    return;
}

sub build_msi {
    my ( $root, $out, $stage ) = @ARG;
    my $perl = File::Spec->catfile( $stage, 'bin', 'perl.exe' );
    if ( !( -f $perl ) ) {
        die "Build Perl core before the MSI: missing $perl\n";
    }
    my $wix = $ENV{WIX_EXE}
        // 'C:\\Program Files\\WiX Toolset v7.0\\bin\\wix.exe';
    if ( !( -f $wix ) ) {
        die "WiX v7 is unavailable: $wix\n";
    }
    my $installer = File::Spec->catdir( $out, 'installer' );
    make_path($installer);
    my $license = File::Spec->catfile( $installer, 'Perl-license.rtf' );
    write_license_rtf( $stage, $license );
    my $source_file
        = File::Spec->catfile( $root, 'installer', 'wix', 'PerlMsvc.wxs' );
    my $msi = File::Spec->catfile( $out, 'perl-msvc-5.44.0-x64.msi' );
    my $candidate
        = File::Spec->catfile( $installer, "perl-msvc-5.44.0-x64-$PID.msi" );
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
    my $option_check
        = File::Spec->catfile( $root, 't', 'verify-msi-options.ps1' );
    my $powershell = File::Spec->catfile( $ENV{SystemRoot} // 'C:\\Windows',
        'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe' );
    run_in( $root, $powershell, '-NoProfile', '-NonInteractive', '-File',
        $option_check, $candidate );
    my $previous = "$msi.previous";

    if ( -f $previous ) {
        unlink $previous or croak "Cannot remove $previous: $OS_ERROR";
    }
    if ( -f $msi ) {
        rename $msi, $previous or croak "Cannot preserve $msi: $OS_ERROR";
    }
    if ( !( rename $candidate, $msi ) ) {
        my $error = $OS_ERROR;
        if ( -f $previous ) {
            rename $previous, $msi;
        }
        croak "Cannot publish $msi: $error";
    }
    if ( -f $previous ) {
        unlink $previous or croak "Cannot remove $previous: $OS_ERROR";
    }
    print "MSI: $msi\n" or croak 'Cannot print: ' . $OS_ERROR;
    return;
}

sub write_license_rtf {
    my ( $stage, $path ) = @ARG;
    my $rtf
        = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Courier New;}}\\f0\\fs18\n";
    for my $name (qw(Artistic Copying)) {
        my $file = File::Spec->catfile( $stage, $name );
        open my $fh, '<:raw', $file or croak "Cannot read $file: $OS_ERROR";
        local $INPUT_RECORD_SEPARATOR = undef;
        my $body = <$fh>;
        close $fh or croak "Cannot close $file: $OS_ERROR";
        $body =~ s/([^\x09\x0A\x0D\x20-\x7E])/?/gxms;
        $body =~ s/([\[{]}])/\[$]1/gxms;
        $body =~ s/\r?\n/\\par\n/gxms;
        $rtf .= "$name\\par\n$body\\par\\par\n";
    }
    write_file( $path, $rtf . "}\n" );
    return;
}

sub create_zip {
    my ( $from, $file ) = @ARG;
    my @files;
    my %excluded = map { $_ => 1 } qw(
        README.win32 README-perl-msvc.txt
        strawberry-5.42-target.json gui-target.json
    );
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( -f $File::Find::name ) {
                    my $relative
                        = File::Spec->abs2rel( $File::Find::name, $from );
                    $relative =~ tr|\\|/|;
                    if (   $relative =~ m{\Alicenses/}xms
                        || $excluded{$relative} )
                    {
                        return;
                    }
                    push @files, $File::Find::name;
                }
            }
        },
        $from
    );
    @files = sort @files;
    if ( !(@files) ) {
        die "Nothing to package\n";
    }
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
        open my $input, '<:raw', $path
            or croak "Cannot read $path: $OS_ERROR";
        my $buffer;
        while ( read $input, $buffer, COPY_BUFFER_BYTES ) {
            $zipper->print($buffer)
                or croak "Cannot write $name: $ZipError\n";
        }
        close $input or croak 'Cannot close file: ' . $OS_ERROR;
    }
    $zipper->close or croak "Cannot finish ZIP: $ZipError\n";
    return;
}
1;
