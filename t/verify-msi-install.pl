#!/usr/bin/env perl
use strict;
use warnings;
use English qw(-no_match_vars);
sub EXPECTED_ITEM_COUNT ()   { return 4; }
sub INSTALLER_REBOOT_CODE () { return 3010; }
sub PROCESS_EXIT_MASK ()     { return 0xff; }
sub PROCESS_EXIT_SHIFT ()    { return 8; }
sub SYSTEM_CALL_FAILURE ()   { return -1; }
our $VERSION = '0.1.0';
use Carp       qw(croak);
use Cwd        qw(abs_path);
use File::Path qw(make_path);
use File::Spec;
use File::Temp   qw(tempdir);
use FindBin      qw($Bin);
use Getopt::Long qw(GetOptions);

my $root = abs_path( File::Spec->catdir( $Bin, q{..} ) );
my $msi  = File::Spec->catfile( $root, 'out', 'perl-msvc-5.44.0-x64.msi' );
my $work = File::Spec->catdir( $root, 'out', 'msi-test' );
my ( $disposable_host, $help ) = ( 0, 0 );

GetOptions(
    'msi=s'            => \$msi,
    'work=s'           => \$work,
    'disposable-host!' => \$disposable_host,
    'help'             => \$help,
) or usage(1);
if ($help) {
    usage(0);
}
if ( !( $OSNAME eq 'MSWin32' ) ) {
    croak "MSI installation checks require Windows\n";
}
if ( !($disposable_host) ) {
    croak "Run only on a disposable Windows host with --disposable-host\n";
}

$msi  = File::Spec->rel2abs($msi);
$work = File::Spec->rel2abs($work);
if ( !( -f $msi ) ) {
    croak "Cannot find MSI package $msi\n";
}
my $check = File::Spec->catfile( $root, 't', 'verify-target-modules.pl' );
if ( !( -f $check ) ) {
    croak "Cannot find target module verifier $check\n";
}
my $msiexec = File::Spec->catfile( $ENV{SystemRoot} // 'C:\\Windows',
    'System32', 'msiexec.exe' );
if ( !( -f $msiexec ) ) {
    croak "Cannot find Windows Installer $msiexec\n";
}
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
    if ( !( -f $perl ) ) {
        croak "MSI did not install $perl\n";
    }
    if ( !( -f $manifest ) ) {
        croak "MSI did not install $manifest\n";
    }
    if ( !( -f $gui_manifest ) ) {
        croak "MSI did not install $gui_manifest\n";
    }
    local %ENV = %ENV;
    delete @ENV{
        qw(PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MB_OPT PERL_MM_OPT)
    };
    run_checked( 'installed module inventory',
        $perl, $check, '--prefix', $prefix, '--manifest', $manifest );
    run_checked( 'installed GUI module inventory',
        $perl,         $check,    '--prefix', $prefix, '--manifest',
        $gui_manifest, '--count', EXPECTED_ITEM_COUNT );
    1;
} or $failure = $EVAL_ERROR;

if ($install_attempted) {
    eval {
        run_checked( 'MSI remove', $msiexec, '/x', $msi, '/qn',
            '/norestart', '/l*v', $remove_log );
        if ( -f $perl ) {
            croak "MSI removal left $perl behind\n";
        }
        1;
    } or $failure = ( $failure // q{} ) . $EVAL_ERROR;
}

print "MSI install log: $install_log\n" or croak 'Cannot print: ' . $OS_ERROR;
print "MSI remove log: $remove_log\n"   or croak 'Cannot print: ' . $OS_ERROR;
if ($failure) {
    croak $failure;
}
print
    "Installed MSI passed the 441-distribution and four-GUI inventory checks\n"
    or croak 'Cannot print: ' . $OS_ERROR;

sub run_checked {
    my ( $label, @command ) = @ARG;
    my $status = system { $command[0] } @command;
    if ( $status == SYSTEM_CALL_FAILURE ) {
        croak "Cannot start $label ($command[0]): $OS_ERROR\n";
    }
    my $exit = $status >> PROCESS_EXIT_SHIFT;

   # Windows Perl keeps only the low eight bits of a native process exit code.
    my $reboot_required = INSTALLER_REBOOT_CODE & PROCESS_EXIT_MASK;
    if ( $exit == 0
        || ( $exit == $reboot_required && $label =~ /^MSI /xms ) )
    {
        return;
    }
    croak "$label failed with exit $exit\n";
}

sub usage {
    my ($exit) = @ARG;
    print
        "Usage: perl t/verify-msi-install.pl [--msi FILE] [--work DIR] --disposable-host\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    exit $exit;
}
