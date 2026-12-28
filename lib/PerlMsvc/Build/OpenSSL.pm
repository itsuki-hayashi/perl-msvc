package PerlMsvc::Build::OpenSSL;

use strict;
use warnings;
use English qw(-no_match_vars);
our $VERSION = '0.1.0';

use Carp           qw(croak);
use Cwd            qw(abs_path getcwd);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path remove_tree);
use File::Spec;
use PerlMsvc::Build::Util qw(replace_once);

use Exporter qw(import);

our @EXPORT_OK = qw(build_and_stage bundle_net_ssleay_dlls);

my $OPENSSL_REVISION = '938b2b47eb2a7c2d12fd0f23aa14b560249883ca';
my @RUNTIME_DLLS     = qw(libcrypto-3-x64.dll libssl-3-x64.dll);
my @IMPORT_LIBS      = qw(libcrypto.lib libssl.lib);

sub build_and_stage {
    my (%args) = @ARG;
    my $root   = _required_path( \%args, 'root' );
    my $out    = _required_path( \%args, 'out' );
    my $stage  = _required_path( \%args, 'stage' );
    my $perl   = $args{host_perl} // $EXECUTABLE_NAME;
    my $run    = $args{run};
    if ( defined $run && ref $run ne 'CODE' ) {
        croak 'run must be a code reference';
    }

    my $source = File::Spec->catdir( $root, 'upstream', 'openssl' );
    if ( !( -f File::Spec->catfile( $source, 'Configure' ) ) ) {
        croak "OpenSSL submodule is missing: $source";
    }
    _check_revision($source);

    my $work   = File::Spec->catdir( $out, 'work', 'openssl-3.5.10' );
    my $prefix = File::Spec->catdir( $out, 'work', 'openssl-install' );
    _remove_owned_tree( $work,   $out );
    _remove_owned_tree( $prefix, $out );
    _copy_tree( $source, $work );
    _patch_build_helpers($work);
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

    if ( $args{test} ) {
        _run( $run, $work, 'nmake', '/nologo', 'test' );
    }
    _run( $run, $work, 'nmake', '/nologo', 'install_sw' );

    _check_products($prefix);
    _stage_license( $stage, $source );
    return $prefix;
}

sub _patch_build_helpers {
    my ($work) = @ARG;
    replace_once(
        File::Spec->catfile(
            $work, 'providers', 'common', 'der', 'oids_to_c.pm'
        ),
        "        use re 'debugcolor';\n",
        "        # Release builds do not need regex tracing.\n"
    );
    replace_once(
        File::Spec->catfile( $work, 'util', 'mkinstallvars.pl' ),
        <<'OLD',
    push @{$values{$k}}, $v;
}

# special case for LIBDIR vs libdir.
OLD
        <<'NEW'
    push @{$values{$k}}, $v;
}
foreach my $k (qw(LIBDIR libdir COMMENT)) {
    $values{$k} ||= [''];
    $values{$k}->[0] //= '';
}

# special case for LIBDIR vs libdir.
NEW
    );
    return;
}

sub bundle_net_ssleay_dlls {
    my (%args) = @ARG;
    my $stage  = _required_path( \%args, 'stage' );
    my $prefix = _required_path( \%args, 'openssl_prefix' );
    my @xs_dlls;

    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                my $path = $File::Find::name;
                if ( $path
                    =~ m{[\\/]auto[\\/]Net[\\/]SSLeay[\\/]SSLeay[.]dll\z}ixms
                    )
                {
                    push @xs_dlls, $File::Find::name;
                }
            },
        },
        $stage
    );
    if ( !( @xs_dlls == 1 ) ) {
        croak 'Expected exactly one installed Net::SSLeay XS DLL, found '
            . scalar @xs_dlls;
    }

    my $destination = dirname( $xs_dlls[0] );
    for my $name (@RUNTIME_DLLS) {
        my $from = File::Spec->catfile( $prefix, 'bin', $name );
        my $to   = File::Spec->catfile( $destination, $name );
        if ( !( -s $from ) ) {
            croak "Missing OpenSSL DLL: $from";
        }
        copy( $from, $to ) or croak "Cannot copy $from to $to: $OS_ERROR";
    }
    return $destination;
}

sub _required_path {
    my ( $args, $key ) = @ARG;
    if ( !( defined $args->{$key} && length $args->{$key} ) ) {
        croak "Missing $key";
    }
    return File::Spec->rel2abs( $args->{$key} );
}

sub _check_revision {
    my ($source) = @ARG;
    local $ENV{GIT_CONFIG_COUNT} = 0;
    open my $fh, q{-|}, 'git', '-C', $source, 'rev-parse', 'HEAD'
        or croak "Cannot inspect OpenSSL revision: $OS_ERROR";
    my $revision = <$fh>;
    close $fh or croak 'Cannot read OpenSSL revision';
    if ( !( defined $revision ) ) {
        croak 'Cannot read OpenSSL revision';
    }
    chomp $revision;
    if ( !( $revision eq $OPENSSL_REVISION ) ) {
        croak "OpenSSL submodule is at $revision, expected $OPENSSL_REVISION";
    }
    return;
}

sub _remove_owned_tree {
    my ( $tree, $out ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $out_path  = abs_path($out);
    my $tree_path = abs_path($tree);
    if ( !( defined $out_path && defined $tree_path ) ) {
        croak "Cannot resolve removal target: $tree";
    }
    $out_path  =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    my $prefix = $out_path . q{/};
    if ( !( index( lc $tree_path, lc $prefix ) == 0 ) ) {
        croak "Refusing to remove path outside output directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

sub _copy_tree {
    my ( $source, $destination ) = @ARG;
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
                if ( $relative eq q{.} ) {
                    return;
                }
                my $target = File::Spec->catfile( $destination, $relative );
                if ( -d $path ) {
                    make_path($target);
                }
                elsif ( -f $path ) {
                    make_path( dirname($target) );
                    copy( $path, $target )
                        or croak "Cannot copy $path to $target: $OS_ERROR";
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
    my ($prefix) = @ARG;
    for my $name (@RUNTIME_DLLS) {
        my $path = File::Spec->catfile( $prefix, 'bin', $name );
        if ( !( -s $path ) ) {
            croak "OpenSSL build did not install $path";
        }
    }
    for my $name (@IMPORT_LIBS) {
        my $path = File::Spec->catfile( $prefix, 'lib', $name );
        if ( !( -s $path ) ) {
            croak "OpenSSL build did not install $path";
        }
    }
    my $header
        = File::Spec->catfile( $prefix, 'include', 'openssl', 'ssl.h' );
    if ( !( -s $header ) ) {
        croak "OpenSSL build did not install $header";
    }
    return;
}

sub _stage_license {
    my ( $stage, $source ) = @ARG;
    my $license_dir = File::Spec->catdir( $stage, 'licenses', 'OpenSSL' );
    my $license     = File::Spec->catfile( $license_dir, 'LICENSE.txt' );
    make_path($license_dir);
    my $source_license = File::Spec->catfile( $source, 'LICENSE.txt' );
    copy( $source_license, $license )
        or croak "Cannot copy $source_license to $license: $OS_ERROR";
    return;
}

sub _run {
    my ( $callback, $directory, @command ) = @ARG;
    if ($callback) {
        return $callback->( $directory, @command );
    }
    my $before = getcwd();
    chdir $directory or croak "Cannot enter $directory: $OS_ERROR";
    my $status = system { $command[0] } @command;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( $status != 0 ) {
        croak "Command failed ($status): @command";
    }
    return;
}

1;
