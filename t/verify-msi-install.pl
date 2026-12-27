#!/usr/bin/env perl
use strict;
use warnings;
use Carp       qw(croak);
use Cwd        qw(abs_path);
use File::Path qw(make_path);
use File::Spec;
use File::Temp   qw(tempdir);
use FindBin      qw($Bin);
use Getopt::Long qw(GetOptions);

my $root = abs_path( File::Spec->catdir( $Bin, '..' ) );
my $msi  = File::Spec->catfile( $root, 'out', 'perl-msvc-5.44.0-x64.msi' );
my $work = File::Spec->catdir( $root, 'out', 'msi-test' );
my ( $disposable_host, $help ) = ( 0, 0 );

GetOptions(
    'msi=s'            => \$msi,
    'work=s'           => \$work,
    'disposable-host!' => \$disposable_host,
    'help'             => \$help,
) or usage(1);
usage(0) if $help;
croak "MSI installation checks require Windows\n" unless $^O eq 'MSWin32';
croak "Run only on a disposable Windows host with --disposable-host\n"
    unless $disposable_host;

$msi  = File::Spec->rel2abs($msi);
$work = File::Spec->rel2abs($work);
croak "Cannot find MSI package $msi\n" unless -f $msi;
my $check = File::Spec->catfile( $root, 't', 'verify-target-modules.pl' );
croak "Cannot find target module verifier $check\n" unless -f $check;
my $msiexec = File::Spec->catfile( $ENV{SystemRoot} // 'C:\\Windows',
    'System32', 'msiexec.exe' );
croak "Cannot find Windows Installer $msiexec\n" unless -f $msiexec;
make_path($work);
my $run_dir     = tempdir( 'run-XXXXXX', DIR => $work, CLEANUP => 0 );
my $prefix      = File::Spec->catdir( $run_dir, 'Installed Perl MSVC' );
my $install_log = File::Spec->catfile( $run_dir, 'install.log' );
my $remove_log  = File::Spec->catfile( $run_dir, 'remove.log' );
my $perl        = File::Spec->catfile( $prefix,  'bin', 'perl.exe' );
my $manifest = File::Spec->catfile( $prefix, 'strawberry-5.42-target.json' );
my $gui_manifest = File::Spec->catfile( $prefix, 'gui-target.json' );

my $install_attempted = 0;
my $failure;
eval {
    $install_attempted = 1;
    run_checked(
        'MSI install',       $msiexec,
        '/i',                $msi,
        '/qn',               '/norestart',
        '/l*v',              $install_log,
        'ALLUSERS=2',        'MSIINSTALLPERUSER=1',
        'INSTALLSCOPE=user', "APPLICATIONFOLDER=$prefix",
        'ASSOCIATE_PL=0'
    );
    croak "MSI did not install $perl\n"         unless -f $perl;
    croak "MSI did not install $manifest\n"     unless -f $manifest;
    croak "MSI did not install $gui_manifest\n" unless -f $gui_manifest;
    local %ENV = %ENV;
    delete @ENV{
        qw(PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MB_OPT PERL_MM_OPT)
    };
    run_checked( 'installed module inventory',
        $perl, $check, '--prefix', $prefix, '--manifest', $manifest );
    run_checked( 'installed GUI module inventory',
        $perl,         $check,    '--prefix', $prefix, '--manifest',
        $gui_manifest, '--count', 4 );
    1;
} or $failure = $@;

if ($install_attempted) {
    eval {
        run_checked( 'MSI remove', $msiexec, '/x', $msi, '/qn',
            '/norestart', '/l*v', $remove_log );
        croak "MSI removal left $perl behind\n" if -f $perl;
        1;
    } or $failure = ( $failure // '' ) . $@;
}

print "MSI install log: $install_log\n";
print "MSI remove log: $remove_log\n";
croak $failure if $failure;
print
    "Installed MSI passed the 441-distribution and four-GUI inventory checks\n";

sub run_checked {
    my ( $label, @command ) = @_;
    my $status = system { $command[0] } @command;
    croak "Cannot start $label ($command[0]): $!\n" if $status == -1;
    my $exit = $status >> 8;

   # Windows Perl keeps only the low eight bits of a native process exit code.
    my $reboot_required = 3010 & 0xff;
    return
        if $exit == 0
        || ( $exit == $reboot_required && $label =~ /^MSI /x );
    croak "$label failed with exit $exit\n";
}

sub usage {
    my ($exit) = @_;
    print
        "Usage: perl t/verify-msi-install.pl [--msi FILE] [--work DIR] --disposable-host\n";
    exit $exit;
}
