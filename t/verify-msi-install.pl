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
use Encode     qw(encode);
use File::Path qw(make_path);
use File::Spec;
use File::Temp   qw(tempdir);
use FindBin      qw($Bin);
use Getopt::Long qw(GetOptions);
use JSON::PP     qw(decode_json);
use MIME::Base64 qw(encode_base64);

main();

sub main {
    my $root = abs_path( File::Spec->catdir( $Bin, q{..} ) );
    my $msi = File::Spec->catfile( $root, 'out', 'perl-msvc-5.44.0-x64.msi' );
    my $work = File::Spec->catdir( $root, 'out', 'msi-test' );
    my ( $disposable_host, $help, $scope ) = ( 0, 0, 'user' );

    GetOptions(
        'msi=s'            => \$msi,
        'work=s'           => \$work,
        'disposable-host!' => \$disposable_host,
        'scope=s'          => \$scope,
        'help'             => \$help,
    ) or usage(1);
    if ($help) {
        usage(0);
    }
    $msi  = File::Spec->rel2abs($msi);
    $work = File::Spec->rel2abs($work);
    my $check = File::Spec->catfile( $root, 't', 'verify-target-modules.pl' );
    my $msiexec = File::Spec->catfile( $ENV{SystemRoot} // 'C:\\Windows',
        'System32', 'msiexec.exe' );
    validate_test_inputs( $disposable_host, $scope, $msi, $check, $msiexec );
    make_path($work);
    my $run_dir = tempdir( 'run-XXXXXX', DIR => $work, CLEANUP => 0 );
    my $prefix
        = $scope eq 'machine'
        ? File::Spec->catdir( ( $ENV{ProgramW6432} // 'C:\\Program Files' ),
        'Perl' )
        : File::Spec->catdir(
        ( $ENV{LOCALAPPDATA} // croak 'LOCALAPPDATA is not set' ),
        'Programs', 'Perl' );
    my $install_log = File::Spec->catfile( $run_dir, 'install.log' );
    my $remove_log  = File::Spec->catfile( $run_dir, 'remove.log' );
    my $perl        = File::Spec->catfile( $prefix,  'bin', 'perl.exe' );
    my $manifest
        = File::Spec->catfile( $prefix, 'strawberry-5.42-target.json' );
    my $gui_manifest = File::Spec->catfile( $prefix, 'gui-target.json' );
    my $bin          = File::Spec->catdir( $prefix, 'bin' );
    my $before       = inspect_registry();
    assert_clean_registry($before);
    my @scope_options
        = $scope eq 'machine'
        ? ( 'ALLUSERS=2', 'MSIINSTALLPERUSER=', 'INSTALLSCOPE=machine' )
        : ();

    my $install_attempted = 0;
    my $failure;
    eval {
        $install_attempted = 1;
        run_checked(
            'MSI install',  $msiexec,
            '/i',           $msi,
            '/qn',          '/norestart',
            '/l*v',         $install_log,
            @scope_options, 'ADD_TO_PATH=1',
            'ASSOCIATE_PL=1'
        );
        verify_installed(
            perl         => $perl,
            check        => $check,
            prefix       => $prefix,
            manifest     => $manifest,
            gui_manifest => $gui_manifest,
            scope        => $scope,
            bin          => $bin,
            before       => $before,
        );
        1;
    } or $failure = $EVAL_ERROR;

    if ($install_attempted) {
        eval {
            run_checked( 'MSI remove', $msiexec, '/x', $msi, '/qn',
                '/norestart', '/l*v', $remove_log );
            verify_removed(
                perl   => $perl,
                scope  => $scope,
                bin    => $bin,
                before => $before,
            );
            1;
        } or $failure = ( $failure // q{} ) . $EVAL_ERROR;
    }

    print "MSI install log: $install_log\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    print "MSI remove log: $remove_log\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    if ($failure) {
        croak $failure;
    }
    print
        "Installed $scope MSI passed module, PATH, PATHEXT, association, and removal checks\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    return;
}

sub validate_test_inputs {
    my ( $disposable_host, $scope, $msi, $check, $msiexec ) = @ARG;
    if ( !( $OSNAME eq 'MSWin32' ) ) {
        croak "MSI installation checks require Windows\n";
    }
    if ( !($disposable_host) ) {
        croak
            "Run only on a disposable Windows host with --disposable-host\n";
    }
    if ( $scope ne 'user' && $scope ne 'machine' ) {
        croak "MSI test scope must be user or machine\n";
    }
    for my $file ( $msi, $check, $msiexec ) {
        if ( !( -f $file ) ) {
            croak "Cannot find MSI test file $file\n";
        }
    }
    return;
}

sub assert_clean_registry {
    my ($state) = @ARG;
    for my $context (qw(user machine)) {
        if (   $state->{$context}{handler}
            || defined $state->{$context}{path_marker}
            || defined $state->{$context}{pathext_marker}
            || defined $state->{$context}{pathext_base_marker} )
        {
            croak
                "Remove an existing Perl MSVC association or PATH entry before MSI testing\n";
        }
    }
    return;
}

sub verify_installed {
    my %arg = @ARG;
    for my $file ( @arg{qw(perl manifest gui_manifest)} ) {
        if ( !( -f $file ) ) {
            croak "MSI did not install $file\n";
        }
    }
    local %ENV = %ENV;
    delete @ENV{
        qw(PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MB_OPT PERL_MM_OPT)
    };
    run_checked( 'installed module inventory',
        $arg{perl}, $arg{check},
        '--prefix', $arg{prefix}, '--manifest', $arg{manifest} );
    run_checked(
        'installed GUI module inventory', $arg{perl},
        $arg{check},                      '--prefix',
        $arg{prefix},                     '--manifest',
        $arg{gui_manifest},               '--count',
        EXPECTED_ITEM_COUNT
    );
    my $installed = inspect_registry();
    my $other     = $arg{scope} eq 'user' ? 'machine' : 'user';
    assert_scope_unchanged( $arg{before}{$other},
        $installed->{$other}, $other );

    if ( !path_contains( $installed->{ $arg{scope} }{path}, $arg{bin} ) ) {
        croak "MSI did not add $arg{bin} to the $arg{scope} PATH\n";
    }
    if ( !defined $installed->{ $arg{scope} }{path_marker} ) {
        croak "MSI did not record its $arg{scope} PATH component\n";
    }
    if (   !pathext_contains( $installed->{ $arg{scope} }{pathext}, '.PL' )
        || !defined $installed->{ $arg{scope} }{pathext_marker} )
    {
        croak "MSI did not add .PL to the $arg{scope} PATHEXT\n";
    }
    if ( $arg{scope} eq 'user'
        && !defined $arg{before}{user}{pathext} )
    {
        for my $extension (qw(.COM .EXE .BAT .CMD)) {
            if (
                !pathext_contains( $installed->{user}{pathext}, $extension ) )
            {
                croak "User PATHEXT lost $extension\n";
            }
        }
        if ( !defined $installed->{user}{pathext_base_marker} ) {
            croak "MSI did not preserve the original user PATHEXT\n";
        }
    }
    if (  !( $installed->{ $arg{scope} }{handler} )
        || ( $installed->{ $arg{scope} }{association} // q{} ) ne
        'PerlMSVC.Script' )
    {
        croak "MSI did not register its $arg{scope} .pl association\n";
    }
    my $command = lc( $installed->{ $arg{scope} }{command} // q{} );
    if ( index( $command, lc $arg{perl} ) < 0 ) {
        croak "MSI .pl command does not point to $arg{perl}\n";
    }
    verify_powershell_script( $installed->{ $arg{scope} }{pathext} );
    return;
}

sub verify_removed {
    my %arg = @ARG;
    if ( -f $arg{perl} ) {
        croak "MSI removal left $arg{perl} behind\n";
    }
    my $removed = inspect_registry();
    my $other   = $arg{scope} eq 'user' ? 'machine' : 'user';
    assert_scope_unchanged( $arg{before}{$other}, $removed->{$other},
        $other );
    if ( path_contains( $removed->{ $arg{scope} }{path}, $arg{bin} )
        || defined $removed->{ $arg{scope} }{path_marker} )
    {
        croak "MSI removal left a $arg{scope} PATH entry behind\n";
    }
    if ( ( $removed->{ $arg{scope} }{pathext} // q{} ) ne
           ( $arg{before}{ $arg{scope} }{pathext} // q{} )
        || defined $removed->{ $arg{scope} }{pathext_marker}
        || defined $removed->{ $arg{scope} }{pathext_base_marker} )
    {
        croak "MSI removal did not restore $arg{scope} PATHEXT\n";
    }
    if ( $removed->{ $arg{scope} }{handler}
        || ( $removed->{ $arg{scope} }{association} // q{} ) eq
        'PerlMSVC.Script'
        || defined $removed->{ $arg{scope} }{command} )
    {
        croak "MSI removal left a $arg{scope} .pl association behind\n";
    }
    return;
}

sub inspect_registry {
    my $script = <<'POWERSHELL';
$ErrorActionPreference = 'Stop'
function Read-Value($root, $path, $name) {
    $key = $root.OpenSubKey($path)
    if ($null -eq $key) { return $null }
    try {
        return $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    } finally {
        $key.Close()
    }
}
function Test-Key($root, $path) {
    $key = $root.OpenSubKey($path)
    if ($null -eq $key) { return $false }
    $key.Close()
    return $true
}
$state = @{}
foreach ($scope in @('user', 'machine')) {
    if ($scope -eq 'user') {
        $root = [Microsoft.Win32.Registry]::CurrentUser
        $environment = 'Environment'
        $marker = 'UserPath'
        $path_ext_marker = 'UserPathExt'
    } else {
        $root = [Microsoft.Win32.Registry]::LocalMachine
        $environment = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
        $marker = 'MachinePath'
        $path_ext_marker = 'MachinePathExt'
    }
    $state[$scope] = @{
        path = Read-Value $root $environment 'Path'
        path_marker = Read-Value $root 'Software\PerlMSVC' $marker
        pathext = Read-Value $root $environment 'PATHEXT'
        pathext_marker = Read-Value $root 'Software\PerlMSVC' $path_ext_marker
        pathext_base_marker = Read-Value $root 'Software\PerlMSVC' 'UserPathExtBase'
        association = Read-Value $root 'Software\Classes\.pl' ''
        handler = Test-Key $root 'Software\Classes\PerlMSVC.Script'
        command = Read-Value $root 'Software\Classes\PerlMSVC.Script\shell\open\command' ''
    }
}
ConvertTo-Json -InputObject $state -Depth 3 -Compress
POWERSHELL
    my $encoded    = encode_base64( encode( 'UTF-16LE', $script ), q{} );
    my $powershell = File::Spec->catfile( $ENV{SystemRoot} // 'C:\\Windows',
        'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe' );
    open my $fh, q{-|}, $powershell, '-NoProfile', '-NonInteractive',
        '-EncodedCommand', $encoded
        or croak "Cannot inspect MSI registry state: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $output = <$fh>;
    close $fh or croak "Cannot inspect MSI registry state: $OS_ERROR";
    return decode_json($output);
}

sub path_contains {
    my ( $path_value, $bin ) = @ARG;
    my $wanted = lc File::Spec->canonpath($bin);
    for my $entry ( split /;/xms, ( $path_value // q{} ) ) {
        $entry =~ s/\A\s+|\s+\z//gxms;
        $entry =~ s/\A"|"\z//gxms;
        if ( lc( File::Spec->canonpath($entry) ) eq $wanted ) {
            return 1;
        }
    }
    return 0;
}

sub pathext_contains {
    my ( $value, $extension ) = @ARG;
    for my $entry ( split /;/xms, ( $value // q{} ) ) {
        $entry =~ s/\A\s+|\s+\z//gxms;
        my $candidate = uc $entry;
        if ( $candidate eq uc $extension ) {
            return 1;
        }
    }
    return 0;
}

sub verify_powershell_script {
    my ($path_ext) = @ARG;
    my $probe_dir  = tempdir( CLEANUP => 1 );
    my $script     = File::Spec->catfile( $probe_dir, 'direct.pl' );
    open my $output, '>', $script
        or croak "Cannot create $script: $OS_ERROR";
    print {$output} 'print "PERL_MSVC_DIRECT_PROBE\\n";', "\n"
        or croak "Cannot write $script: $OS_ERROR";
    close $output or croak "Cannot close $script: $OS_ERROR";

    my $quoted_script = $script;
    $quoted_script =~ s/'/''/gxms;
    my $quoted_path_ext = $path_ext;
    $quoted_path_ext =~ s/'/''/gxms;
    my $command = "\$env:PATHEXT = '$quoted_path_ext'; & '$quoted_script'";
    my $encoded = encode_base64( encode( 'UTF-16LE', $command ), q{} );
    my $windows_powershell
        = File::Spec->catfile( $ENV{SystemRoot} // 'C:\\Windows',
        'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe' );
    my $power_shell_7
        = File::Spec->catfile( $ENV{ProgramFiles} // 'C:\\Program Files',
        'PowerShell', '7', 'pwsh.exe' );

    for my $powershell ( $windows_powershell, $power_shell_7 ) {
        next if !( -f $powershell );
        open my $capture, q{-|}, $powershell, '-NoProfile',
            '-NonInteractive', '-EncodedCommand', $encoded
            or croak "Cannot start $powershell: $OS_ERROR";
        local $INPUT_RECORD_SEPARATOR = undef;
        my $result = <$capture> // q{};
        close $capture
            or croak "Direct .pl invocation failed in $powershell";
        if ( $result !~ /PERL_MSVC_DIRECT_PROBE/xms ) {
            croak "Direct .pl invocation opened outside $powershell\n";
        }
    }
    return;
}

sub assert_scope_unchanged {
    my ( $before, $after, $scope ) = @ARG;
    my $encoder = JSON::PP->new;
    $encoder->canonical;
    if ( $encoder->encode($before) ne $encoder->encode($after) ) {
        croak "MSI changed the unrelated $scope registry scope\n";
    }
    return;
}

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
        "Usage: perl t/verify-msi-install.pl [--msi FILE] [--work DIR] [--scope user|machine] --disposable-host\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    exit $exit;
}
