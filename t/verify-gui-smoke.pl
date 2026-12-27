#!/usr/bin/env perl
use strict;
use warnings;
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
die "Usage: perl t/verify-gui-smoke.pl [--tool TOOL]\n" if @ARGV;
die "GUI smoke tests require Windows\n" unless $^O eq 'MSWin32';

{
    local %ENV = %ENV;
    delete @ENV{
        qw(PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MM_OPT PERL_MB_OPT TCLLIBPATH TCL_LIBRARY TK_LIBRARY)
    };
    my $windows = $ENV{SystemRoot} // 'C:\\Windows';
    local $ENV{PATH} = join ';', dirname($^X),
        File::Spec->catdir( $windows, 'System32' ), $windows;

    if ( defined $selected ) {
        my $check = $checks{$selected}
            or die "Unknown GUI toolkit $selected\n";
        $check->();
        print "$selected GUI smoke passed\n";
        exit 0;
    }

    my $script = abs_path($0) or die "Cannot resolve $0: $!\n";
    for my $name (@tools) {
        my $status = system {$^X} $^X, $script, '--tool', $name;
        die "Cannot start $name GUI smoke: $!\n" if $status == -1;
        die "$name GUI smoke failed with status $status\n"
            if $status != 0;
    }
    print "All four GUI smoke tests passed\n";
}

sub check_prima {
    require Prima;
    Prima->import('Application');
    my $window = Prima::MainWindow->new( visible => 0, size => [ 80, 60 ] );
    die "Prima did not create a hidden window\n"
        unless $window && $window->alive;
    my $directory = tempdir( CLEANUP => 1 );
    my $gif       = File::Spec->catfile( $directory, 'prima.gif' );
    my $image     = Prima::Image->new( width => 2, height => 2 );
    die "Prima did not create an image\n" unless $image;
    $image->save($gif) or die "Prima could not save GIF: $@\n";
    die "Prima saved an empty GIF\n" unless -s $gif;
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
    die "Tk did not create a label\n" unless $label->isa('Tk::Label');

    for my $format (qw(PNG JPEG)) {
        my $data = $image->data( -format => $format );
        die "Tk returned empty $format data\n" if length($data) <= 20;
    }
    $window->destroy();
    return;
}

sub check_tcl_tk {
    require Tcl::Tk;
    my $interpreter = Tcl::Tk->new();
    my $window      = $interpreter->mainwindow();
    $window->withdraw();
    my $label = $window->Label( -text => 'Perl MSVC Tcl::Tk probe' );
    $label->pack();
    $interpreter->call( 'update', 'idletasks' );
    $window->destroy();
    return;
}

sub check_win32_gui {
    require Win32::GUI;
    my $window = Win32::GUI::Window->new(
        -name    => 'PerlMsvcProbe',
        -size    => [ 80, 60 ],
        -visible => 0,
    );
    die "Win32::GUI did not create a hidden window\n" unless $window;
    my $label = $window->AddLabel(
        -name => 'ProbeLabel',
        -text => 'Perl MSVC Win32::GUI probe',
    );
    die "Win32::GUI did not create a label\n" unless $label;
    Win32::GUI::DestroyWindow($window)
        or die "Win32::GUI could not destroy its window\n";
    return;
}
