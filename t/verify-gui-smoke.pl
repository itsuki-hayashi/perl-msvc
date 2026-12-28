#!/usr/bin/env perl
use strict;
use warnings;
use Carp    qw(croak);
use English qw(-no_match_vars);
sub GUI_CONTENT_LIMIT ()   { return 20; }
sub GUI_WINDOW_HEIGHT ()   { return 60; }
sub GUI_WINDOW_WIDTH ()    { return 80; }
sub SYSTEM_CALL_FAILURE () { return -1; }
our $VERSION = '0.1.0';
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Spec;
use File::Temp   qw(tempdir);
use Getopt::Long qw(GetOptions);

my @tools  = ( 'Prima', 'Tk', 'Tcl::Tk', 'Win32::GUI' );
my %checks = (
    'Prima'      => \&check_prima,
    'Tk'         => \&check_tk,
    'Tcl::Tk'    => \&check_tcl_tk,
    'Win32::GUI' => \&check_win32_gui,
);

my $selected;
GetOptions( 'tool=s' => \$selected )
    or die "Usage: perl t/verify-gui-smoke.pl [--tool TOOL]\n";
if (@ARGV) {
    die "Usage: perl t/verify-gui-smoke.pl [--tool TOOL]\n";
}
if ( !( $OSNAME eq 'MSWin32' ) ) {
    die "GUI smoke tests require Windows\n";
}

{
    local %ENV = %ENV;
    delete @ENV{
        qw(PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MM_OPT PERL_MB_OPT TCLLIBPATH TCL_LIBRARY TK_LIBRARY)
    };
    my $windows = $ENV{SystemRoot} // 'C:\\Windows';
    local $ENV{PATH} = join q{;}, dirname($EXECUTABLE_NAME),
        File::Spec->catdir( $windows, 'System32' ), $windows;

    if ( defined $selected ) {
        my $check = $checks{$selected}
            or die "Unknown GUI toolkit $selected\n";
        $check->();
        print "$selected GUI smoke passed\n"
            or croak 'Cannot print: ' . $OS_ERROR;
        exit 0;
    }

    my $script = abs_path($PROGRAM_NAME)
        or die "Cannot resolve $PROGRAM_NAME: $OS_ERROR\n";
    for my $name (@tools) {
        my $status = system {$EXECUTABLE_NAME} $EXECUTABLE_NAME, $script,
            '--tool', $name;
        if ( $status == SYSTEM_CALL_FAILURE ) {
            die "Cannot start $name GUI smoke: $OS_ERROR\n";
        }
        if ( $status != 0 ) {
            die "$name GUI smoke failed with status $status\n";
        }
    }
    print "All four GUI smoke tests passed\n"
        or croak 'Cannot print: ' . $OS_ERROR;
}

sub check_prima {
    require Prima;
    Prima->import('Application');
    my $window = Prima::MainWindow->new(
        visible => 0,
        size    => [ GUI_WINDOW_WIDTH, GUI_WINDOW_HEIGHT ]
    );
    if ( !( $window && $window->alive ) ) {
        die "Prima did not create a hidden window\n";
    }
    my $directory = tempdir( CLEANUP => 1 );
    my $gif       = File::Spec->catfile( $directory, 'prima.gif' );
    my $image     = Prima::Image->new( width => 2, height => 2 );
    if ( !($image) ) {
        die "Prima did not create an image\n";
    }
    $image->save($gif) or die "Prima could not save GIF: $EVAL_ERROR\n";
    if ( !( -s $gif ) ) {
        die "Prima saved an empty GIF\n";
    }
    $window->destroy;
    return;
}

sub check_tk {
    require Tk;
    require Tk::JPEG;
    require Tk::PNG;
    my $window = MainWindow->new();
    $window->withdraw();
    my $label = $window->Label( -text => 'Perl MSVC Tk probe' );
    $label->pack();
    my $image = $window->Photo( -width => 2, -height => 2 );
    $image->put( '#ff0000', -to => 0, 0, 2, 2 );
    $window->update();

    if ( !( $label->isa('Tk::Label') ) ) {
        die "Tk did not create a label\n";
    }

    for my $format (qw(PNG JPEG)) {
        my $data = $image->data( -format => $format );
        if ( length($data) <= GUI_CONTENT_LIMIT ) {
            die "Tk returned empty $format data\n";
        }
    }
    $window->destroy();
    return;
}

sub check_tcl_tk {
    my $conflict = tempdir( CLEANUP => 1 );
    my $fake     = File::Spec->catfile( $conflict, 'tcl9tk91.dll' );
    open my $out, q{>}, $fake or die "Cannot create $fake: $OS_ERROR\n";
    close $out or die "Cannot close $fake: $OS_ERROR\n";
    local $ENV{PATH} = $conflict . q{;} . $ENV{PATH};
    require Tcl::Tk;
    my $interpreter = Tcl::Tk->new();
    my $window      = $interpreter->mainwindow();
    my $tcl_version = $interpreter->Eval('info patchlevel');
    my $tk_version  = $interpreter->Eval('package provide Tk');

    if ( !( $tcl_version eq '9.1.0' && $tk_version eq '9.1.0' ) ) {
        die
            "Tcl::Tk loaded Tcl $tcl_version and Tk $tk_version, expected 9.1.0\n";
    }
    $window->withdraw();
    my $label = $window->Label( -text => 'Perl MSVC Tcl::Tk probe' );
    $label->pack();
    $interpreter->call( 'update', 'idletasks' );
    $window->destroy();
    check_tcl_tk_focus();
    return;
}

sub check_tcl_tk_focus {
    my $tclsh = File::Spec->catfile( dirname($EXECUTABLE_NAME),
        q{..}, 'site', 'native', 'tcltk', 'bin', 'tclsh91.exe' );
    if ( !( -s $tclsh ) ) {
        die "Missing bundled Tcl shell $tclsh\n";
    }
    my $directory = tempdir( CLEANUP => 1 );
    my $script    = File::Spec->catfile( $directory, 'tk-focus.tcl' );
    my $source    = <<'TCL';
package require Tk 9.1.0
wm withdraw .
toplevel .t
wm withdraw .t
update
for {set attempt 0} {$attempt < 3 && [focus] ne ""} {incr attempt} {
    destroy .t
    toplevel .t
    wm withdraw .t
    update
}
if {[focus] ne ""} {
    puts stderr "Tk focus regression precondition was unavailable"
    exit 3
}
event generate .t <Enter> -focus 1 -detail NotifyAncestor -when now
if {[focus] ne ".t"} {
    puts stderr "Tk did not acquire implicit focus"
    exit 4
}
event generate .t <Leave> -focus 1 -detail NotifyAncestor -when now
if {[focus] ne ""} {
    puts stderr "Tk did not release implicit focus"
    exit 5
}
exit 0
TCL
    open my $out, q{>}, $script or die "Cannot write $script: $OS_ERROR\n";
    print {$out} $source or die "Cannot write $script: $OS_ERROR\n";
    close $out           or die "Cannot close $script: $OS_ERROR\n";
    my $status = system {$tclsh} $tclsh, $script;

    if ( $status == SYSTEM_CALL_FAILURE ) {
        die "Cannot start Tk focus regression: $OS_ERROR\n";
    }
    if ( $status != 0 ) {
        die "Tk focus regression failed with status $status\n";
    }
    print "Tcl::Tk focus regression passed\n"
        or croak 'Cannot print: ' . $OS_ERROR;
    return;
}

sub check_win32_gui {
    require Win32::GUI;
    my $window = Win32::GUI::Window->new(
        -name    => 'PerlMsvcProbe',
        -size    => [ GUI_WINDOW_WIDTH, GUI_WINDOW_HEIGHT ],
        -visible => 0,
    );
    if ( !($window) ) {
        die "Win32::GUI did not create a hidden window\n";
    }
    my $label = $window->AddLabel(
        -name => 'ProbeLabel',
        -text => 'Perl MSVC Win32::GUI probe',
    );
    if ( !($label) ) {
        die "Win32::GUI did not create a label\n";
    }
    Win32::GUI::DestroyWindow($window)
        or die "Win32::GUI could not destroy its window\n";
    return;
}
