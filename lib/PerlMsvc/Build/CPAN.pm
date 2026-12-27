package PerlMsvc::Build::CPAN;

use strict;
use warnings;
use English qw(-no_match_vars);
our $VERSION = '0.1.0';
sub SHA256_BITS ()        { return 256; }
sub WRITABLE_FILE_MODE () { return oct '644'; }
sub DOLLAR_SIGN ()        { return q{$}; }

use Archive::Tar                 ();
use Carp                         qw(croak);
use Cwd                          qw(abs_path getcwd);
use Digest::SHA                  ();
use Encode                       qw(encode);
use Exporter                     qw(import);
use File::Basename               qw(basename dirname);
use File::Copy                   qw(copy);
use File::Find                   qw(find);
use File::Path                   qw(make_path remove_tree);
use File::Spec                   ();
use JSON::PP                     qw(decode_json);
use MIME::Base64                 qw(encode_base64);
use List::Util                   qw(any);
use PerlMsvc::Build::Graphics    ();
use PerlMsvc::Build::MathNative  ();
use PerlMsvc::Build::Native      ();
use PerlMsvc::Build::OpenSSL     qw(bundle_net_ssleay_dlls);
use PerlMsvc::Build::PrimaNative ();
use PerlMsvc::Build::TclNative   ();
use PerlMsvc::Build::Util        qw(replace_once);

our @EXPORT_OK = qw(install_locked_modules);
my @HOST_PERL_ENV
    = qw(PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MM_OPT PERL_MB_OPT);
my %EXTERNAL_NATIVE = (
    'berkeley-db' => {
        prepare => \&PerlMsvc::Build::Native::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::Native::bundle_for_entry,
    },
    'xz' => {
        prepare => \&PerlMsvc::Build::Native::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::Native::bundle_for_entry,
    },
    'libxml2' => {
        prepare => \&PerlMsvc::Build::Native::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::Native::bundle_for_entry,
    },
    'libxslt' => {
        prepare => \&PerlMsvc::Build::Native::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::Native::bundle_for_entry,
    },
    'libssh2' => {
        prepare => \&PerlMsvc::Build::Native::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::Native::bundle_for_entry,
    },
    'libgd' => {
        prepare => \&PerlMsvc::Build::Graphics::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::Graphics::bundle_for_entry,
    },
    'gmp' => {
        prepare => \&PerlMsvc::Build::MathNative::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::MathNative::bundle_for_entry,
    },
    'mpfr' => {
        prepare => \&PerlMsvc::Build::MathNative::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::MathNative::bundle_for_entry,
    },
    'mpc' => {
        prepare => \&PerlMsvc::Build::MathNative::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::MathNative::bundle_for_entry,
    },
    'prima' => {
        prepare => \&PerlMsvc::Build::PrimaNative::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::PrimaNative::bundle_for_entry,
    },
    'tcl91' => {
        prepare => \&PerlMsvc::Build::TclNative::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::TclNative::bundle_for_entry,
    },
    'tk91' => {
        prepare => \&PerlMsvc::Build::TclNative::prepare_for_entry,
        bundle  => \&PerlMsvc::Build::TclNative::bundle_for_entry,
    },
);

sub install_locked_modules {
    my (%arg) = @ARG;
    for my $key (qw(root out stage target_perl work cache run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for CPAN installation";
        }
    }
    local %ENV = %ENV;
    _clear_host_perl_env();
    my $lock_file = File::Spec->catfile( $arg{root}, 'cpan-lock.json' );
    my $lock      = _read_lock($lock_file);
    my $work      = File::Spec->catdir( $arg{work}, 'cpan' );
    make_path( $work, $arg{cache} );
    my $run      = $arg{run};
    my $resuming = defined $arg{resume};

    for my $entry ( @{ $lock->{distributions} } ) {
        if ($resuming) {
            if ( !( $entry->{name} eq $arg{resume} ) ) { next; }
            $resuming = 0;
        }
        my $archive = _cached_archive( $entry, \%arg );
        my $source  = _extract( $archive, $entry, $work );
        _prepare_source( $entry, $source, $arg{root} );
        print "CPAN: $entry->{name}\n" or croak 'Cannot print: ' . $OS_ERROR;
        local $ENV{SKIP_WIN32_GUI_GRID}
            = $entry->{name} eq 'Win32-GUI-1.14'
            ? 1
            : $ENV{SKIP_WIN32_GUI_GRID};
        if ( $entry->{name}
            =~ /\A(?:Net-SSLeay|Crypt-OpenSSL-[[:alnum:]_-]+|Crypt-SSLeay)-/xms
            )
        {
            if ( !( defined $arg{openssl_prefix} ) ) {
                croak "OpenSSL prefix required for $entry->{name}";
            }
            my $openssl_bin
                = File::Spec->catdir( $arg{openssl_prefix}, 'bin' );
            my $openssl_include
                = File::Spec->catdir( $arg{openssl_prefix}, 'include' );
            my $openssl_lib
                = File::Spec->catdir( $arg{openssl_prefix}, 'lib' );
            local $ENV{OPENSSL_PREFIX}  = $arg{openssl_prefix};
            local $ENV{OPENSSL_INCLUDE} = $openssl_include;
            local $ENV{OPENSSL_LIB}     = $openssl_lib;
            local $ENV{LIB}  = $openssl_lib . q{;} . ( $ENV{LIB}  // q{} );
            local $ENV{PATH} = $openssl_bin . q{;} . ( $ENV{PATH} // q{} );
            _build_and_install( $entry, $source, \%arg, $run );

            if ( $entry->{name} =~ /\ANet-SSLeay-/xms ) {
                bundle_net_ssleay_dlls(
                    stage          => $arg{stage},
                    openssl_prefix => $arg{openssl_prefix},
                );
            }
            elsif ( $entry->{name} ne 'Crypt-OpenSSL-Guess-0.15' ) {
                _bundle_crypt_openssl_dlls(
                    stage          => $arg{stage},
                    openssl_prefix => $arg{openssl_prefix},
                    entry          => $entry,
                );
            }
        }
        elsif ( $entry->{native} ) {
            _build_native_entry( $entry, $source, \%arg, $run );
        }
        elsif ( $entry->{name} eq 'PDL-2.106' ) {
            require PerlMsvc::Build::PDL;
            my $options = PerlMsvc::Build::PDL::build_options();
            local %ENV = ( %ENV, %{ $options->{env} } );
            _build_and_install( $entry, $source, \%arg, $run,
                $options->{makefile_args} );
            PerlMsvc::Build::PDL::bundle_support(
                root  => $arg{root},
                stage => $arg{stage},
            );
        }
        else {
            _build_and_install( $entry, $source, \%arg, $run );
        }
        _copy_licenses( $entry, $source, $arg{stage} );
        _verify_scripts( $entry, $arg{stage} );
    }
    if ($resuming) {
        croak "Unknown resume distribution $arg{resume}";
    }
    _remove_install_metadata( $arg{stage} );
    my $license_dir = File::Spec->catdir( $arg{stage}, 'licenses', 'cpan' );
    make_path($license_dir);
    copy( $lock_file, File::Spec->catfile( $license_dir, 'lock.json' ) )
        or croak "Cannot copy CPAN lock to $license_dir: $OS_ERROR";
    return;
}

sub _build_native_entry {
    my ( $entry, $source, $arg, $run ) = @ARG;
    my $kind = $entry->{native};
    if ( exists $EXTERNAL_NATIVE{$kind} ) {
        return _build_external_native_entry( $entry, $source, $arg, $run );
    }
    my $prefix = $arg->{native_prefixes}{$kind}
        or croak "Missing $kind native prefix for $entry->{name}";
    my ( $options, $bundle );
    if ( $kind eq 'expat' ) {
        require PerlMsvc::Build::Expat;
        $options = PerlMsvc::Build::Expat::build_options( prefix => $prefix );
        $bundle  = sub {
            PerlMsvc::Build::Expat::bundle_dll(
                stage  => $arg->{stage},
                prefix => $prefix
            );
        };
    }
    elsif ( $kind eq 'libffi' ) {
        require PerlMsvc::Build::FFI;
        $options = PerlMsvc::Build::FFI::build_options( prefix => $prefix );
        if ( $entry->{name} eq 'FFI-Raw-0.32' ) {
            my $import
                = File::Spec->catfile( $prefix, 'lib', 'libffi-8.lib' );
            my $alias = File::Spec->catfile( $prefix, 'lib', 'ffi.lib' );
            if ( -f $alias ) {
                chmod WRITABLE_FILE_MODE, $alias
                    or croak
                    "Cannot make FFI::Raw import alias writable: $OS_ERROR";
            }
            copy( $import, $alias )
                or croak
                "Cannot create FFI::Raw import alias $alias: $OS_ERROR";
            $bundle = sub {
                _bundle_ffi_raw( stage => $arg->{stage}, prefix => $prefix );
            };
        }
        else {
            $bundle = sub {
                PerlMsvc::Build::FFI::bundle_dll(
                    stage  => $arg->{stage},
                    prefix => $prefix
                );
            };
        }
    }
    elsif ( $kind eq 'zlib' ) {
        require PerlMsvc::Build::Zlib;
        $options = PerlMsvc::Build::Zlib::build_options( prefix => $prefix );
        $bundle  = sub {
            PerlMsvc::Build::Zlib::verify_nytprof(
                stage   => $arg->{stage},
                source  => $source,
                version => '1.4',
            );
        };
    }
    else {
        require PerlMsvc::Build::Database;
        $options = PerlMsvc::Build::Database::dbd_build_options(
            kind   => $kind,
            prefix => $prefix
        );
        $bundle = sub {
            PerlMsvc::Build::Database::bundle_database_dlls(
                kind           => $kind,
                stage          => $arg->{stage},
                prefix         => $prefix,
                openssl_prefix => $arg->{openssl_prefix},
            );
        };
    }
    _run_native_build(
        entry   => $entry,
        source  => $source,
        build   => $arg,
        run     => $run,
        prefix  => $prefix,
        options => $options,
        bundle  => $bundle,
    );
    return;
}

sub _bundle_ffi_raw {
    my (%arg) = @ARG;
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]FFI[\\/]Raw[\\/]Raw[.]dll\z}ixms )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak 'Expected one FFI::Raw XS DLL, found ' . scalar @xs;
    }
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libffi-8.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libffi-8.dll' );
    if ( -f $dest ) {
        chmod WRITABLE_FILE_MODE, $dest
            or croak "Cannot make FFI::Raw DLL writable: $OS_ERROR";
    }
    copy( $source, $dest )
        or croak "Cannot bundle FFI::Raw DLL $dest: $OS_ERROR";
    return;
}

sub _bundle_crypt_openssl_dlls {
    my (%arg) = @ARG;
    my $name = $arg{entry}{name};
    my @module_parts;
    if ( $name =~ /\ACrypt-OpenSSL-([[:alnum:]_]+)-\d/xms ) {
        @module_parts = ( qw(Crypt OpenSSL), $1 );
    }
    elsif ( $name =~ /\ACrypt-SSLeay-\d/xms ) {
        @module_parts = qw(Crypt SSLeay);
    }
    else {
        croak "Unexpected OpenSSL XS distribution $name";
    }
    my $auto = File::Spec->catdir( $arg{stage}, 'site', 'lib', 'auto',
        @module_parts );
    if ( !( -d $auto ) ) {
        croak "Missing installed OpenSSL XS directory $auto";
    }
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                my $basename = basename($File::Find::name);
                if (   $basename =~ /[.]dll\z/ixms
                    && $basename !~ /\Alib(?:crypto|ssl)-3-x64[.]dll\z/ixms )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $auto
    );
    if ( !( @xs == 1 ) ) {
        croak "Expected installed OpenSSL XS DLL for $name, found "
            . scalar @xs;
    }
    my $destination = dirname( $xs[0] );
    for my $dll (qw(libcrypto-3-x64.dll libssl-3-x64.dll)) {
        my $from = File::Spec->catfile( $arg{openssl_prefix}, 'bin', $dll );
        my $to   = File::Spec->catfile( $destination, $dll );
        if ( !( -s $from ) ) {
            croak "Missing pinned OpenSSL DLL $from";
        }
        if ( -f $to ) {
            chmod WRITABLE_FILE_MODE, $to
                or croak "Cannot make $to writable: $OS_ERROR";
        }
        copy( $from, $to )
            or croak "Cannot bundle $from beside $xs[0]: $OS_ERROR";
    }
    return;
}

sub _build_external_native_entry {
    my ( $entry, $source, $arg, $run ) = @ARG;
    my $recipe = $EXTERNAL_NATIVE{ $entry->{native} }
        or croak "No native recipe for $entry->{name}";
    my $options = $recipe->{prepare}->(
        root           => $arg->{root},
        out            => $arg->{out},
        stage          => $arg->{stage},
        source         => $source,
        entry          => $entry,
        target_perl    => $arg->{target_perl},
        openssl_prefix => $arg->{openssl_prefix},
        run            => $run,
    );
    my $prefix = $options->{prefix}
        or croak "Missing native prefix for $entry->{name}";
    _prepare_external_native_source( $entry, $source );
    my $bundle = sub {
        $recipe->{bundle}->(
            stage  => $arg->{stage},
            source => $source,
            entry  => $entry,
            prefix => $prefix,
        );
        if ( $entry->{name} eq 'Alien-GMP-1.16' ) {
            _fix_alien_gmp_relocation( $arg->{stage} );
            _fix_alien_wrapper_msvc_spaces( $arg->{stage} );
        }
    };
    _run_native_build(
        entry   => $entry,
        source  => $source,
        build   => $arg,
        run     => $run,
        prefix  => $prefix,
        options => $options,
        bundle  => $bundle,
    );
    return;
}

sub _fix_alien_gmp_relocation {
    my ($stage) = @ARG;
    my $module
        = File::Spec->catfile( $stage, 'site', 'lib', 'Alien', 'GMP.pm' );
    open my $fh, '<:raw', $module or croak "Cannot read $module: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $module: $OS_ERROR";
    if ( index( $body, 'sub _msvc_gmp_sdk_path' ) >= 0 ) {
        if ( index( $body, '__GMP_LIBGMP_DLL=1' ) >= 0 ) {
            return;
        }
        replace_once( $module, <<'OLD_GMP_CFLAGS', <<'NEW_GMP_CFLAGS' );
sub cflags {
    return '-I"' . _msvc_gmp_sdk_path('include') . '"';
}
OLD_GMP_CFLAGS
sub cflags {
    return '-I"' . _msvc_gmp_sdk_path('include')
        . '" -D__GMP_LIBGMP_DLL=1';
}
NEW_GMP_CFLAGS
        return;
    }
    replace_once( $module,
        q{our } . DOLLAR_SIGN . q{VERSION = '1.16'; # VERSION},
        <<'GMP_RELOCATION' );
our $VERSION = '1.16'; # VERSION

use Cwd           qw(abs_path);
use File::Basename qw(dirname);
use File::Spec     ();

sub _msvc_gmp_sdk_path {
    my (@parts) = @_;
    my $path = File::Spec->catfile(
        dirname(__FILE__), File::Spec->updir,
        qw(auto share native gmp), @parts
    );
    return abs_path($path)
        || die "Missing bundled GMP SDK file $path";
}

sub cflags {
    return '-I"' . _msvc_gmp_sdk_path('include')
        . '" -D__GMP_LIBGMP_DLL=1';
}

sub libs {
    return '"' . _msvc_gmp_sdk_path('lib', 'gmp.lib') . '"';
}

sub cflags_static { return cflags() }
sub libs_static   { return libs() }
GMP_RELOCATION
    return;
}

sub _fix_alien_wrapper_msvc_spaces {
    my ($stage) = @ARG;
    my $module = File::Spec->catfile( $stage, 'site', 'lib',
        'Alien', 'Base', 'Wrapper.pm' );
    open my $fh, '<:raw', $module or croak "Cannot read $module: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $module: $OS_ERROR";
    if ( index( $body, 'perl-msvc: quote MSVC flags with spaces' ) < 0 ) {
        replace_once( $module, <<'WRAPPER_ORIGINAL', <<'WRAPPER_MSVC' );
      $x =~ s/(\s)/\\$1/g;
WRAPPER_ORIGINAL
      # perl-msvc: quote MSVC flags with spaces after shellwords splitting.
      if ($^O eq 'MSWin32' && $x =~ /\s/) {
        $x = qq{"$x"};
      }
      else {
        $x =~ s/(\s)/\\$1/g;
      }
WRAPPER_MSVC
    }
    if ( index( $body, 'perl-msvc: preserve MSVC library search paths' ) < 0 )
    {
        replace_once( $module,
            <<'WRAPPER_LIBS_ORIGINAL', <<'WRAPPER_LIBS_MSVC' );
  push @mm, LIBS      => ["@ldflags_L @ldflags_l"];
WRAPPER_LIBS_ORIGINAL
  # perl-msvc: preserve MSVC library search paths after shellwords splitting.
  push @mm, LIBS      => [ $^O eq 'MSWin32'
    ? _join(@ldflags_L, @ldflags_l)
    : "@ldflags_L @ldflags_l" ];
WRAPPER_LIBS_MSVC
    }
    return;
}

sub _prepare_external_native_source {
    my ( $entry, $source ) = @ARG;
    if ( $entry->{name} eq 'Alien-GMP-1.16' ) {
        replace_once(
            File::Spec->catfile( $source, 'alienfile' ),
            q[) for ({ libs => '-lgmp', cflags => '' }, { libs => '-lgmp', cflags => '-I/usr/include/gmp' });],
            q[) for ({ libs => 'gmp.lib', cflags => '' });]
        );
    }
    if ( $entry->{name} eq 'Math-BigInt-GMP-1.7003' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            q{'LIBS'               => ['-lgmp'],},
            q{'LIBS'               => ['gmp.lib'],}
        );
    }
    if ( $entry->{name} eq 'Math-Prime-Util-GMP-0.54' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            q{LIBS         => ['-lgmp -lm'],},
            q{LIBS         => ['gmp.lib'],}
        );
    }
    if ( $entry->{name} eq 'Math-MPFR-4.47' ) {
        my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
        replace_once(
            $makefile,
            q{our }
                . DOLLAR_SIGN
                . q{LIBS = }
                . DOLLAR_SIGN
                . q<args{ LIBS } || "-lmpfr -lgmp";>,
            q{our }
                . DOLLAR_SIGN
                . q{LIBS = }
                . DOLLAR_SIGN
                . q<args{ LIBS } || "mpfr.lib gmp.lib";>
        );
        replace_once(
            $makefile,
            q{my }
                . DOLLAR_SIGN
                . q{libs_opt = [ '-lmpfr -lgmp -lquadmath' ];},
            q{my } . DOLLAR_SIGN . q{libs_opt = [ 'mpfr.lib gmp.lib' ];}
        );
        replace_once(
            File::Spec->catfile( $source, 'Prec', 'Makefile.PL' ),
            q{'LIBS' => } . DOLLAR_SIGN . q{LIBS,},
            q{'LIBS' => ['mpfr.lib gmp.lib'],}
        );
        replace_once(
            File::Spec->catfile( $source, 'Random', 'Makefile.PL' ),
            q{'LIBS'     => } . DOLLAR_SIGN . q{LIBS,},
            q{'LIBS'     => ['mpfr.lib gmp.lib'],}
        );
    }
    if ( $entry->{name} eq 'Math-MPC-1.43' ) {
        for my $dir ( q{}, qw(Ball Radius) ) {
            replace_once(
                File::Spec->catfile( $source, $dir, 'Makefile.PL' ),
                q{my } . DOLLAR_SIGN . q{libopts = '-lmpc -lmpfr -lgmp';},
                q{my }
                    . DOLLAR_SIGN
                    . q{libopts = 'mpc.lib mpfr.lib gmp.lib';}
            );
        }
        replace_once(
            File::Spec->catfile( $source, 'Constant', 'Makefile.PL' ),
            q{'LIBS'     => } . DOLLAR_SIGN . q{LIBS,},
            q{'LIBS'     => ['mpc.lib mpfr.lib gmp.lib'],}
        );
    }
    return;
}

sub _run_native_build {
    my (%arg)   = @ARG;
    my $options = $arg{options};
    my $prefix  = $arg{prefix};
    my $build   = $arg{build};
    local %ENV = ( %ENV, %{ $options->{env} } );
    for my $name ( @{ $options->{unset_env} // [] } ) {
        delete $ENV{$name};
    }
    local $ENV{PATH}
        = File::Spec->catdir( $prefix,                  'bin' ) . q{;}
        . File::Spec->catdir( $prefix,                  'lib' ) . q{;}
        . File::Spec->catdir( $build->{openssl_prefix}, 'bin' ) . q{;}
        . ( $ENV{PATH} // q{} );
    _build_and_install( $arg{entry}, $arg{source}, $build, $arg{run},
        $options->{makefile_args} );
    $arg{bundle}->();
    return;
}

sub _prepare_source {
    my ( $entry, $source, $root ) = @ARG;
    _prepare_gui_source( $entry, $source );
    if ( $entry->{name} eq 'Module-Pluggable-6.4' ) {

        # NMAKE passes the unquoted slash path as a directory to perl.exe.
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            DOLLAR_SIGN
                . q{(PERL) installscripts/remove_stale_core_copies.pl},
            DOLLAR_SIGN
                . q{(PERL) "installscripts/remove_stale_core_copies.pl"}
        );
    }
    elsif ( $entry->{name} eq 'PDL-2.106' ) {
        require PerlMsvc::Build::PDL;
        PerlMsvc::Build::PDL::prepare_source(
            root   => $root,
            source => $source,
        );
    }
    elsif ( $entry->{name} eq 'Devel-NYTProf-6.16' ) {
        require PerlMsvc::Build::Zlib;
        PerlMsvc::Build::Zlib::prepare_nytprof_source( source => $source, );
    }
    if ( $entry->{name} eq 'PPM-2.1.9' ) {
        _prepare_ppm_source($source);
    }
    if ( $entry->{name} eq 'Cpanel-JSON-XS-4.86' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            "sub depend {\n",
            "sub depend {\n  return q{} if \$^O eq 'MSWin32';\n"
        );
    }
    if ( $entry->{name} eq 'Mock-Config-0.05' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            "sub depend {\n",
            "sub depend {\n  return q{} if \$^O eq 'MSWin32';\n"
        );
    }
    if ( $entry->{name} eq 'String-Escape-2010.002' ) {

        # Its optional Unix "makefile" target collides with Makefile on NMAKE.
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            q(sub MY::postamble { <<'<<' }),
            q<sub MY::postamble { return q{} if > . q{$}
                . q(^O eq 'MSWin32'; <<'<<' })
        );
    }
    if ( $entry->{name} eq 'PAR-Packer-1.064' ) {
        replace_once(
            File::Spec->catfile( $source, 'myldr', 'Makefile.PL' ),
            q{my }
                . DOLLAR_SIGN
                . q{ldflags = "}
                . DOLLAR_SIGN
                . q{lddebug}
                . DOLLAR_SIGN
                . q{pldflags }
                . DOLLAR_SIGN
                . q{perl58lib";},
            "my \$ldflags = \"\$lddebug\$pldflags \$perl58lib\";\n\$ldflags .= \" \$Config{libs}\" if \$^O eq 'MSWin32';"
        );
    }
    if ( $entry->{name} eq 'Imager-1.041' ) {
        replace_once(
            File::Spec->catfile( $source, 'W32', 'Makefile.PL' ),
            q{   libbase => "gdi32",},
            q{   libbase => ["gdi32", "user32"],}
        );
    }
    if ( $entry->{name} eq 'Win32-File-Object-0.02' ) {
        replace_once( File::Spec->catfile( $source, 'Makefile.PL' ),
            <<'ENV_DUMP', "# perl-msvc: omit verbose build environment output\n" );
foreach ( sort keys %ENV ) {
	print "\$ENV{$_} = '$ENV{$_}';\n";
}
ENV_DUMP
    }
    if ( $entry->{name} eq 'Devel-CheckLib-1.16' ) {
        replace_once(
            File::Spec->catfile( $source, 'lib', 'Devel', 'CheckLib.pm' ),
            q{_findcc(); # bomb out early if there's no compiler},
            q{# Compiler discovery occurs when a library check is requested.}
        );
    }
    if ( $entry->{name} eq 'Term-ReadLine-Perl-1.0303' ) {
        my $module = File::Spec->catfile( $source, 'ReadLine', 'Perl.pm' );
        replace_once( $module, "sub new {\n",
            "sub new {\n  require Term::ReadLine;\n" );
        replace_once( $module, <<'READLINE_EAGER', <<'READLINE_LAZY' );
	      tkRunning => Term::ReadLine::Stub->Features->{'tkRunning'},
	      ornaments => Term::ReadLine::Stub->Features->{'ornaments'},
READLINE_EAGER
	      # Stub features are resolved when requested.
READLINE_LAZY
        replace_once( $module, 'sub Features { \%features; }',
            <<'READLINE_FEATURES' );
sub Features {
  require Term::ReadLine;
  my $stub = Term::ReadLine::Stub->Features;
  $features{tkRunning} = $stub->{tkRunning};
  $features{ornaments} = $stub->{ornaments};
  \%features;
}
READLINE_FEATURES
    }
    if (   $entry->{name} eq 'Crypt-OpenSSL-Random-0.17'
        || $entry->{name} eq 'Crypt-OpenSSL-RSA-0.42' )
    {
        replace_once(
            File::Spec->catfile( $source, 'hints', 'MSWin32.pl' ),
            "if (my \$libs = `pkg-config --libs libssl libcrypto 2>nul`) {\n",
            "if (\$ENV{OPENSSL_LIB}) {\n  \$self->{LIBS} = [ \"-L\$ENV{OPENSSL_LIB} -lssl -lcrypto\" ];\n} elsif (my \$libs = `pkg-config --libs libssl libcrypto 2>nul`) {\n"
        );
    }
    if ( $entry->{name} eq 'Crypt-OpenSSL-X509-2.1.6' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            q{  LIBS => [openssl_lib_paths(). } . DOLLAR_SIGN . q{libs],},
            q{  LIBS => }
                . DOLLAR_SIGN
                . q{^O eq 'MSWin32' ? ["-L}
                . DOLLAR_SIGN
                . q<ENV{OPENSSL_LIB} -lssl -lcrypto"] : [openssl_lib_paths(). >
                . DOLLAR_SIGN
                . q{libs],}
        );
    }
    if ( $entry->{name} eq 'Crypt-SSLeay-0.72' ) {
        my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
        replace_once(
            $makefile,
            "sub filter_libs {\n    my \$opt = shift;\n    my \$libs = shift;\n",
            "sub filter_libs {\n    my \$opt = shift;\n    my \$libs = shift;\n    return [qw(ssl crypto)] if \$^O eq 'MSWin32' && \$ENV{OPENSSL_LIB};\n"
        );
        replace_once( $makefile, <<'SSLEAY_LIBS_OLD', <<'SSLEAY_LIBS_NEW' );
        LIBS => $opt{libpath}
                ? [ join ' ', "-L$opt{libpath}", map "-l$_", @$libs ]
                : [ join ' ', map "-l$_", @$libs ]
        ,
SSLEAY_LIBS_OLD
        LIBS => $^O eq 'MSWin32' && $ENV{OPENSSL_LIB}
                ? [ "-L$ENV{OPENSSL_LIB} -lssl -lcrypto" ]
                : $opt{libpath}
                ? [ join ' ', "-L$opt{libpath}", map "-l$_", @$libs ]
                : [ join ' ', map "-l$_", @$libs ]
        ,
SSLEAY_LIBS_NEW
        my $xs = File::Spec->catfile( $source, 'SSLeay.xs' );
        replace_once( $xs, <<'SSLEAY_METHODS_OLD', <<'SSLEAY_METHODS_NEW' );
        if(ssl_version == 23) {
            ctx = SSL_CTX_new(SSLv23_client_method());
        }
        else if(ssl_version == 3) {
            ctx = SSL_CTX_new(SSLv3_client_method());
        }
        else {
#ifndef OPENSSL_NO_SSL2
            /* v2 is the default */
            ctx = SSL_CTX_new(SSLv2_client_method());
#else
            /* v3 is the default */
            ctx = SSL_CTX_new(SSLv3_client_method());
#endif
        }
SSLEAY_METHODS_OLD
        ctx = SSL_CTX_new(TLS_client_method());
SSLEAY_METHODS_NEW
        my $generated = File::Spec->catfile( $source, 'SSLeay.c' );
        if ( -f $generated ) {
            unlink $generated
                or croak "Cannot remove stale $generated: $OS_ERROR";
        }
    }
    return;
}

sub _prepare_gui_source {
    my ( $entry, $source ) = @ARG;
    if ( $entry->{name} eq 'Tcl-1.54' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            q{my }
                . DOLLAR_SIGN
                . q{tclcfg = `}
                . DOLLAR_SIGN
                . q{tclsh tclcfg.tcl`;},
            q{my }
                . DOLLAR_SIGN
                . q{tclcfg = `"}
                . DOLLAR_SIGN
                . q{tclsh" tclcfg.tcl`;}
        );
    }
    if ( $entry->{name} eq 'Tcl-Tk-1.53' ) {
        replace_once(
            File::Spec->catfile(
                $source, 'lib', 'Tcl', 'Fallback', 'widget.pm'
            ),
            "package require Tk 8.4\npackage require snit\n",
            "package require Tk\npackage require snit\n"
        );
    }
    if ( $entry->{name} eq 'Tk-804.036' ) {
        replace_once(
            File::Spec->catfile(
                $source, 'pTk', 'mTk', 'xlib', 'X11', 'X.h'
            ),
            "#ifndef X_H\n#define X_H\n",
            "#ifndef X_H\n#define X_H\n\n#if defined(_WIN32) && defined(_MSC_VER)\n#   include <windows.h>\n#endif\n"
        );
        replace_once(
            File::Spec->catfile( $source, 'JPEG', 'Makefile.jpeg.maybe' ),
            <<'TK_JPEG_OLD', <<'TK_JPEG_MSVC' );
  else
   {
    copy("jconfig.v32","jconfig.h") ||
     die "Cannot copy jconfig.v32 to jconfig.h:$!";
    $file = 'makefile.v32';
TK_JPEG_OLD
  else
   {
    copy("jconfig.vc","jconfig.h") ||
     die "Cannot copy jconfig.vc to jconfig.h:$!";
    $file = 'makefile.v32';
TK_JPEG_MSVC
    }
    if ( $entry->{name} eq 'Win32-GUI-1.14' ) {
        my $header = File::Spec->catfile( $source, 'GUI.h' );
        replace_once(
            $header,
            '#if defined(PERL_IMPLICIT_CONTEXT)',
            '#if defined(PERL_IMPLICIT_CONTEXT) || defined(MULTIPLICITY)'
        );
        replace_once( $header, <<'OLD_GUI_CONTEXT', <<'NEW_GUI_CONTEXT' );
#       ifdef USE_THREADS
#         define PERLUD_DECLARE struct perl_thread *aTHX
#       else
#         define PERLUD_DECLARE PerlInterpreter *aTHX
#       endif
OLD_GUI_CONTEXT
#       define PERLUD_DECLARE PerlInterpreter *aTHX
NEW_GUI_CONTEXT
        my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
        replace_once(
            $makefile,
            q{BUILD_TOOLS  => './build_tools'},
            q{BUILD_TOOLS  => 'build_tools'}
        );
        for my $tool (qw(doReadme doPodDocs doHTMLDocs)) {
            replace_once(
                $makefile,
                DOLLAR_SIGN
                    . q{(PERL) -I}
                    . DOLLAR_SIGN
                    . q{(BUILD_TOOLS) }
                    . DOLLAR_SIGN
                    . q{(BUILD_TOOLS)/}
                    . $tool . '.pl',
                DOLLAR_SIGN
                    . q{(PERL) "-I}
                    . DOLLAR_SIGN
                    . q{(BUILD_TOOLS)" "}
                    . DOLLAR_SIGN
                    . q{(BUILD_TOOLS)/}
                    . $tool . '.pl"'
            );
        }
    }
    return;
}

sub _prepare_ppm_source {
    my ($source) = @ARG;
    my $module = File::Spec->catfile( $source, 'lib', 'PPM.pm' );
    replace_once(
        $module,
        DOLLAR_SIGN
            . q<options{'BUILDDIR'} = >
            . DOLLAR_SIGN
            . q(elem->{BUILDDIR};),
        DOLLAR_SIGN
            . q<options{'BUILDDIR'} = >
            . DOLLAR_SIGN
            . q(elem->{BUILDDIR} || File::Spec->tmpdir;)
    );
    my $config = File::Spec->catfile( $source, 'ppm.xml' );
    if ( !( -f $config ) ) {
        croak "Missing PPM config template $config";
    }
    open my $fh, '>:raw', $config or croak "Cannot write $config: $OS_ERROR";
    print {$fh} <<'PPM_CONFIG' or croak "Cannot write $config: $OS_ERROR";
<PPMCONFIG>
    <PPMVER>2,1,9,0</PPMVER>
    <PLATFORM CPU="x64" OSVALUE="MSWin32" OSVERSION="10,0,0,0" />
    <OPTIONS BUILDDIR="" CLEAN="1" CONFIRM="1" DOWNLOADSTATUS="16384" FORCEINSTALL="0" IGNORECASE="1" MORE="24" ROOT="" TRACE="0" TRACEFILE="PPM.LOG" VERBOSE="0" />
    <PPMPRECIOUS>PPM</PPMPRECIOUS>
</PPMCONFIG>
PPM_CONFIG
    close $fh or croak "Cannot close $config: $OS_ERROR";
    return;
}

sub _read_lock {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid CPAN lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{distributions} eq 'ARRAY' ) ) {
        croak 'CPAN lock needs a distributions array';
    }
    my %seen;

    for my $entry ( @{ $lock->{distributions} } ) {
        _validate_lock_entry($entry);
        if ( $seen{ $entry->{name} }++ ) {
            croak "Duplicate CPAN distribution $entry->{name}";
        }
    }
    return $lock;
}

sub _validate_lock_entry {
    my ($entry) = @ARG;
    if ( !( ref $entry eq 'HASH' ) ) {
        croak 'Invalid CPAN lock entry';
    }
    for my $key (qw(name archive url sha256)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key in CPAN lock";
        }
    }
    if ( !( $entry->{name} =~ /\A[[:alnum:]][[:alnum:]_.+-]*\z/xms ) ) {
        croak "Unsafe CPAN distribution name $entry->{name}";
    }
    if ( !( $entry->{url} =~ m{\Ahttps://cpan[.]metacpan[.]org/}xms ) ) {
        croak "Invalid CPAN URL $entry->{url}";
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak "Invalid SHA-256 for $entry->{name}";
    }
    if (!(  $entry->{archive}
            =~ /\A[[:alnum:]][[:alnum:]_.+-]*[.](?:tar[.]gz|tgz)\z/xms
        )
        )
    {
        croak "Unsafe archive name $entry->{archive}";
    }
    if ( !( $entry->{url} =~ m{/\Q$entry->{archive}\E\z}xms ) ) {
        croak "Archive name differs from URL for $entry->{name}";
    }
    if ( exists $entry->{makefile_args} ) {
        _validate_makefile_args($entry);
    }
    if ( exists $entry->{native} ) {
        _validate_native_kind($entry);
    }
    if ( exists $entry->{notice_files} ) {
        _validate_notice_files($entry);
    }
    if ( exists $entry->{scripts} ) {
        _validate_scripts($entry);
    }
    return;
}

sub _validate_notice_files {
    my ($entry) = @ARG;
    if ( !( ref $entry->{notice_files} eq 'ARRAY' ) ) {
        croak "Invalid notice files for $entry->{name}";
    }
    for my $relative ( @{ $entry->{notice_files} } ) {
        if (!(  $relative =~ m{\A[[:alnum:]_.+-]+(?:/[[:alnum:]_.+-]+)*\z}xms
            )
            )
        {
            croak "Unsafe notice file $relative for $entry->{name}";
        }
        if ( $relative =~ m{(?:\A|/)[.][.]?(?:/|\z)}xms ) {
            croak "Unsafe notice file $relative for $entry->{name}";
        }
    }
    return;
}

sub _validate_native_kind {
    my ($entry) = @ARG;
    my %allowed = map { $ARG => 1 } qw(postgresql mysql expat libffi zlib);
    for my $kind ( keys %EXTERNAL_NATIVE ) {
        $allowed{$kind} = 1;
    }
    if ( !( $allowed{ $entry->{native} } ) ) {
        croak "Unsupported native client for $entry->{name}";
    }
    return;
}

sub _validate_scripts {
    my ($entry) = @ARG;
    if ( !( ref $entry->{scripts} eq 'ARRAY' ) ) {
        croak "Invalid scripts list for $entry->{name}";
    }
    for my $script ( @{ $entry->{scripts} } ) {
        if ( !( $script =~ /\A[[:alnum:]][[:alnum:]_.+-]*\z/xms ) ) {
            croak "Unsafe script name for $entry->{name}";
        }
    }
    return;
}

sub _validate_makefile_args {
    my ($entry) = @ARG;
    if ( !( ref $entry->{makefile_args} eq 'ARRAY' ) ) {
        croak "Invalid Makefile.PL arguments for $entry->{name}";
    }
    for my $argument ( @{ $entry->{makefile_args} } ) {
        if ( ref $argument || $argument =~ /[\r\n\x00]/xms ) {
            croak "Invalid Makefile.PL argument for $entry->{name}";
        }
    }
    return;
}

sub _cached_archive {
    my ( $entry, $arg ) = @ARG;
    my $archive
        = File::Spec->catfile( $arg->{cache}, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$PID";
    if ( -e $temp ) {
        unlink $temp;
    }
    my $url = $entry->{url};
    my $script
        = q{$}
        . q{ErrorActionPreference = 'Stop'; } . q{$}
        . q{ProgressPreference = 'SilentlyContinue'; }
        . 'Invoke-WebRequest -UseBasicParsing -Uri '
        . _ps_quote($url)
        . ' -OutFile '
        . _ps_quote($temp);
    my $encoded = encode_base64( encode( 'UTF-16LE', $script ), q{} );
    eval {
        $arg->{run}->(
            $arg->{root}, 'powershell.exe', '-NoProfile', '-NonInteractive',
            '-EncodedCommand', $encoded
        );
        _check_hash( $temp, $entry->{sha256} );
        rename $temp, $archive
            or croak "Cannot cache $archive: $OS_ERROR";
    } or do {
        my $error = $EVAL_ERROR;
        if ( -f $temp ) {
            unlink $temp;
        }
        croak $error;
    };
    return $archive;
}

sub _ps_quote {
    my ($value) = @ARG;
    $value =~ s/'/''/gxms;
    return "'$value'";
}

sub _check_hash {
    my ( $path, $want ) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    my $got = Digest::SHA->new(SHA256_BITS)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    if ( !( $got eq $want ) ) {
        croak "SHA-256 mismatch for $path: expected $want, got $got";
    }
    return;
}

sub _extract {
    my ( $archive, $entry, $work ) = @ARG;
    my $target = File::Spec->catdir( $work, $entry->{name} );
    _remove_owned_tree( $target, $work );
    make_path($target);
    my $tar = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read CPAN archive $archive";
    my %roots;
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        if (   $name =~ m{\A[/\\]}xms
            || $name =~ m{[\\]}xms
            || $name =~ m{\A[[:alpha:]]:}xms
            || $name =~ m{(?:\A|/)[.][.](?:/|\z)}xms )
        {
            croak "Unsafe path $name in $archive";
        }
        if ( $item->is_symlink || $item->is_hardlink ) {
            croak "Unsafe link $name in $archive";
        }
        my ($top) = split m{/}xms, $name;
        if ( length $top ) {
            $roots{$top} = 1;
        }
    }
    if ( !( keys(%roots) == 1 ) ) {
        croak "Archive $archive must have one top-level directory";
    }
    my ($root_name) = keys %roots;
    my $before = getcwd();
    chdir $target or croak "Cannot enter $target: $OS_ERROR";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $EVAL_ERROR;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( !($okay) ) {
        croak $error;
    }
    my $source = File::Spec->catdir( $target, $root_name );
    if ( !( -d $source ) ) {
        croak "Archive did not create $source";
    }
    return $source;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    if ( !( defined $work_path && defined $tree_path ) ) {
        croak "Cannot resolve CPAN work directory: $tree";
    }
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $work_path . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside CPAN work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

sub _build_and_install {
    my ( $entry, $source, $arg, $run, $extra_args ) = @ARG;
    local %ENV = %ENV;
    _clear_host_perl_env();
    my $perl       = $arg->{target_perl};
    my $target_bin = dirname($perl);
    local $ENV{PATH} = $target_bin . q{;} . ( $ENV{PATH} // q{} );
    if ( -f File::Spec->catfile( $source, 'Makefile.PL' ) ) {
        my @source_include
            = -d File::Spec->catdir( $source, 'inc' ) ? ('-I.') : ();
        $run->(
            $source, $perl, @source_include, 'Makefile.PL',
            'INSTALLDIRS=site',
            @{ $entry->{makefile_args} // [] },
            @{ $extra_args // [] }
        );
        if ( ( $entry->{native} // q{} ) eq 'libgd' ) {
            PerlMsvc::Build::Graphics::prepare_generated_makefile(
                source => $source );
        }
        if ( $entry->{name} eq 'Crypt-Twofish-2.18' ) {
            $run->( $source, $perl, '-I.', 'tab/tables.pl' );
            if ( !( -s File::Spec->catfile( $source, 'tables.h' ) ) ) {
                croak
                    'Crypt::Twofish table generator did not create tables.h';
            }
        }
        if ( $entry->{name} eq 'Unicode-LineBreak-2019.001' ) {
            my $sombok_lib = File::Spec->catdir( $source, 'sombok', 'lib' );
            if ( !( -d $sombok_lib ) ) {
                croak "Missing bundled sombok source $sombok_lib";
            }
            make_path( File::Spec->catdir( $sombok_lib, 'lib' ) );
        }
        $run->( $source, 'nmake', '/nologo' );
        if ( $arg->{test} && $entry->{test} ) {
            $run->( $source, 'nmake', '/nologo', 'test' );
        }
        $run->( $source, 'nmake', '/nologo', 'install' );
    }
    elsif ( -f File::Spec->catfile( $source, 'Build.PL' ) ) {
        $run->( $source, $perl, 'Build.PL', '--installdirs', 'site' );
        $run->( $source, $perl, 'Build' );
        if ( $arg->{test} && $entry->{test} ) {
            $run->( $source, $perl, 'Build', 'test' );
        }
        $run->( $source, $perl, 'Build', 'install' );
    }
    else {
        croak "No supported build file in $source";
    }
    return;
}

sub _clear_host_perl_env {
    delete @ENV{@HOST_PERL_ENV};
    return;
}

sub _copy_licenses {
    my ( $entry, $source, $stage ) = @ARG;
    opendir my $dh, $source or croak "Cannot list $source: $OS_ERROR";
    my @names
        = grep {/\A(?:LICENSE|LICENCE|COPYING|Artistic)(?:[._-].*)?\z/ixms}
        readdir $dh;
    if ( !(@names) ) {
        rewinddir $dh;
        @names = grep {/\AREADME(?:[._-].*)?\z/ixms} readdir $dh;
    }
    closedir $dh or croak "Cannot close $source: $OS_ERROR";
    my $dest
        = File::Spec->catdir( $stage, 'licenses', 'cpan', $entry->{name} );
    if ( @names || @{ $entry->{notice_files} // [] } ) {
        make_path($dest);
    }
    for my $name (@names) {
        my $from = File::Spec->catfile( $source, $name );
        if ( !( -f $from ) ) { next; }
        my $to = File::Spec->catfile( $dest, basename($name) );
        if ( -f $to ) {
            chmod WRITABLE_FILE_MODE, $to
                or croak "Cannot make $to writable: $OS_ERROR";
        }
        copy( $from, $to ) or croak "Cannot copy $from to $to: $OS_ERROR";
    }
    for my $relative ( @{ $entry->{notice_files} // [] } ) {
        my @parts = split m{/}xms, $relative;
        my $from  = File::Spec->catfile( $source, @parts );
        if ( !( -s $from ) ) {
            croak "Missing required notice $from";
        }
        my $to = File::Spec->catfile( $dest, @parts );
        make_path( dirname($to) );
        if ( -f $to ) {
            chmod WRITABLE_FILE_MODE, $to
                or croak "Cannot make $to writable: $OS_ERROR";
        }
        copy( $from, $to ) or croak "Cannot copy $from to $to: $OS_ERROR";
    }
    return;
}

sub _verify_scripts {
    my ( $entry, $stage ) = @ARG;
    for my $script ( @{ $entry->{scripts} // [] } ) {
        my @candidates = (
            File::Spec->catfile( $stage, 'bin',  "$script.bat" ),
            File::Spec->catfile( $stage, 'site', 'bin', "$script.bat" ),
        );
        if ( !( any { -s $ARG } @candidates ) ) {
            croak "Missing bundled launcher $script.bat for $entry->{name}";
        }
    }
    return;
}

sub _remove_install_metadata {
    my ($stage) = @ARG;
    my $site = File::Spec->catdir( $stage, 'site' );
    if ( !( -d $site ) ) {
        return;
    }
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                my $name = basename($File::Find::name);
                if ( !( $name eq '.packlist' || $name eq 'perllocal.pod' ) ) {
                    return;
                }
                chmod WRITABLE_FILE_MODE, $File::Find::name
                    or croak
                    "Cannot make $File::Find::name writable: $OS_ERROR";
                unlink $File::Find::name
                    or croak "Cannot remove $File::Find::name: $OS_ERROR";
            }
        },
        $site
    );
    my $perllocal = File::Spec->catfile( $stage, 'lib', 'perllocal.pod' );
    if ( -f $perllocal ) {
        chmod WRITABLE_FILE_MODE, $perllocal
            or croak "Cannot make $perllocal writable: $OS_ERROR";
        unlink $perllocal or croak "Cannot remove $perllocal: $OS_ERROR";
    }
    return;
}

1;
