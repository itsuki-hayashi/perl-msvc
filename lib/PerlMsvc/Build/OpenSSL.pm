package PerlMsvc::Build::OpenSSL;

use strict;
use warnings;

use Carp           qw(croak);
use Cwd            qw(abs_path getcwd);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path remove_tree);
use File::Spec;

use Exporter qw(import);

our @EXPORT_OK = qw(build_and_stage bundle_net_ssleay_dlls);

my $OPENSSL_REVISION = '938b2b47eb2a7c2d12fd0f23aa14b560249883ca';
my @RUNTIME_DLLS     = qw(libcrypto-3-x64.dll libssl-3-x64.dll);
my @IMPORT_LIBS      = qw(libcrypto.lib libssl.lib);

sub build_and_stage {
    my (%args) = @_;
    my $root   = _required_path( \%args, 'root' );
    my $out    = _required_path( \%args, 'out' );
    my $stage  = _required_path( \%args, 'stage' );
    my $perl   = $args{host_perl} // $^X;
    my $run    = $args{run};
    croak 'run must be a code reference'
        if defined $run && ref $run ne 'CODE';

    my $source = File::Spec->catdir( $root, 'upstream', 'openssl' );
    croak "OpenSSL submodule is missing: $source"
        unless -f File::Spec->catfile( $source, 'Configure' );
    _check_revision($source);

    my $work   = File::Spec->catdir( $out, 'work', 'openssl-3.5.10' );
    my $prefix = File::Spec->catdir( $out, 'work', 'openssl-install' );
    _remove_owned_tree( $work,   $out );
    _remove_owned_tree( $prefix, $out );
    _copy_tree( $source, $work );
    make_path($prefix);

    _run( $run, $work, 'nasm', '-v' );
    _run(
        $run,                 $work,
        $perl,                'Configure',
        'VC-WIN64A',          'shared',
        'no-autoload-config', 'no-zlib',
        "--prefix=$prefix",   '--libdir=lib'
    );
    _run( $run, $work, 'nmake', '/nologo' );
    _run( $run, $work, 'nmake', '/nologo', 'test' ) if $args{test};
    _run( $run, $work, 'nmake', '/nologo', 'install_sw' );

    _check_products($prefix);
    _stage_development_files( $prefix, $stage, $source );
    return $prefix;
}

sub bundle_net_ssleay_dlls {
    my (%args) = @_;
    my $stage  = _required_path( \%args, 'stage' );
    my $prefix = _required_path( \%args, 'openssl_prefix' );
    my @xs_dlls;

    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                my $path = $File::Find::name;
                push @xs_dlls, $File::Find::name
                    if $path
                    =~ m{[\\/]auto[\\/]Net[\\/]SSLeay[\\/]SSLeay\.dll\z}ix;
            },
        },
        $stage
    );
    croak 'Expected exactly one installed Net::SSLeay XS DLL, found '
        . scalar @xs_dlls
        unless @xs_dlls == 1;

    my $destination = dirname( $xs_dlls[0] );
    for my $name (@RUNTIME_DLLS) {
        my $from = File::Spec->catfile( $prefix, 'bin', $name );
        my $to   = File::Spec->catfile( $destination, $name );
        croak "Missing OpenSSL DLL: $from" unless -s $from;
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
    }
    return $destination;
}

sub _required_path {
    my ( $args, $key ) = @_;
    croak "Missing $key" unless defined $args->{$key} && length $args->{$key};
    return File::Spec->rel2abs( $args->{$key} );
}

sub _check_revision {
    my ($source) = @_;
    open my $fh, '-|', 'git', '-C', $source, 'rev-parse', 'HEAD'
        or croak "Cannot inspect OpenSSL revision: $!";
    my $revision = <$fh>;
    close $fh or croak 'Cannot read OpenSSL revision';
    croak 'Cannot read OpenSSL revision' unless defined $revision;
    chomp $revision;
    croak "OpenSSL submodule is at $revision, expected $OPENSSL_REVISION"
        unless $revision eq $OPENSSL_REVISION;
    return;
}

sub _remove_owned_tree {
    my ( $tree, $out ) = @_;
    return unless -d $tree;
    my $out_path  = abs_path($out);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve removal target: $tree"
        unless defined $out_path && defined $tree_path;
    $out_path  =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    my $prefix = $out_path . '/';
    croak "Refusing to remove path outside output directory: $tree"
        unless index( lc $tree_path, lc $prefix ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

sub _copy_tree {
    my ( $source, $destination ) = @_;
    make_path($destination);
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $path     = $File::Find::name;
                my $relative = File::Spec->abs2rel( $path, $source );
                if ( $relative eq '.git' ) {
                    $File::Find::prune = 1;
                    return;
                }
                return if $relative eq '.';
                my $target = File::Spec->catfile( $destination, $relative );
                if ( -d $path ) {
                    make_path($target);
                }
                elsif ( -f $path ) {
                    make_path( dirname($target) );
                    copy( $path, $target )
                        or croak "Cannot copy $path to $target: $!";
                }
                else {
                    croak "Unexpected OpenSSL source entry: $path";
                }
            },
        },
        $source
    );
    return;
}

sub _check_products {
    my ($prefix) = @_;
    for my $name (@RUNTIME_DLLS) {
        my $path = File::Spec->catfile( $prefix, 'bin', $name );
        croak "OpenSSL build did not install $path" unless -s $path;
    }
    for my $name (@IMPORT_LIBS) {
        my $path = File::Spec->catfile( $prefix, 'lib', $name );
        croak "OpenSSL build did not install $path" unless -s $path;
    }
    my $header
        = File::Spec->catfile( $prefix, 'include', 'openssl', 'ssl.h' );
    croak "OpenSSL build did not install $header" unless -s $header;
    return;
}

sub _stage_development_files {
    my ( $prefix, $stage, $source ) = @_;
    my $sdk = File::Spec->catdir( $stage, 'sdk', 'openssl' );
    _copy_tree(
        File::Spec->catdir( $prefix, 'include' ),
        File::Spec->catdir( $sdk,    'include' )
    );
    my $library_dir = File::Spec->catdir( $sdk, 'lib' );
    make_path($library_dir);
    for my $name (@IMPORT_LIBS) {
        my $from = File::Spec->catfile( $prefix, 'lib', $name );
        my $to   = File::Spec->catfile( $library_dir, $name );
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
    }
    my $license_dir = File::Spec->catdir( $stage, 'licenses', 'OpenSSL' );
    my $license     = File::Spec->catfile( $license_dir, 'LICENSE.txt' );
    make_path($license_dir);
    my $source_license = File::Spec->catfile( $source, 'LICENSE.txt' );
    copy( $source_license, $license )
        or croak "Cannot copy $source_license to $license: $!";
    return;
}

sub _run {
    my ( $callback, $directory, @command ) = @_;
    return $callback->( $directory, @command ) if $callback;
    my $before = getcwd();
    chdir $directory or croak "Cannot enter $directory: $!";
    my $status = system { $command[0] } @command;
    chdir $before or croak "Cannot return to $before: $!";
    croak "Command failed ($status): @command" if $status != 0;
    return;
}

1;
