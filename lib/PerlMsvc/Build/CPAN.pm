package PerlMsvc::Build::CPAN;

use strict;
use warnings;
use English qw(-no_match_vars);
our $VERSION = '0.1.0';
sub SHA256_BITS ()        { return 256; }
sub WRITABLE_FILE_MODE () { return oct '644'; }
sub DOLLAR_SIGN ()        { return q{$}; }
sub DSA_FILE_APIS ()      { return 6; }
sub DSA_READ_APIS ()      { return 3; }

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
use PerlMsvc::Build::Util        qw(replace_once run_in write_file);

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
        _prepare_b_c_source( $entry, $source, $arg{root} );
        _prepare_opcodes_source( $entry, $source );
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

sub _prepare_catalyst_support_source {
    my ( $entry, $source ) = @ARG;
    if ( $entry->{name} eq 'Module-Install-1.21' ) {

        # File::Remove can leave nested directories pending deletion on Win32.
        replace_once(
            File::Spec->catfile( $source, qw(t lib MyTest.pm) ),
            <<'ORIGINAL', <<'PATCHED'
	File::Remove::remove( \1, $dir );
	windows_delay();
ORIGINAL
	for (1 .. 5) {
		File::Remove::remove( \1, $dir );
		windows_delay();
		last unless -d $dir;
	}
PATCHED
        );
    }
    if ( $entry->{name} eq 'File-ChangeNotify-0.31' ) {

        # The upstream probe returns true even when symlink creation fails.
        replace_once(
            File::Spec->catfile(
                $source, qw(t lib File ChangeNotify TestHelper.pm)
            ),
            <<'ORIGINAL', <<'PATCHED'
    skip_all 'This platform does not support symlinks.'
        unless eval {
        ## no critic (InputOutput::RequireCheckedSyscalls)
        symlink $dir2 => $symlink;
        1;
        };
ORIGINAL
    skip_all 'This platform does not support symlinks.'
        unless symlink $dir2 => $symlink;
PATCHED
        );
    }
    if ( $entry->{name} eq 'Locale-Maketext-Lexicon-1.00' ) {

        # Newer PPI parses the underscore function as a Word token.
        replace_once(
            File::Spec->catfile(
                $source, qw(lib Locale Maketext Extract Plugin PPI.pm)
            ),
            <<'ORIGINAL', <<'PATCHED'
my %subnames = map { $_ => 1 } qw (translate maketext gettext l loc x __);
ORIGINAL
my %subnames = map { $_ => 1 } qw (translate maketext gettext l loc x _ __);
PATCHED
        );
    }
    return;
}

sub _prepare_source {
    my ( $entry, $source, $root ) = @ARG;
    _prepare_gui_source( $entry, $source );
    _prepare_catalyst_support_source( $entry, $source );
    _prepare_alien_libxml2_source( $entry, $source );
    _prepare_b_lint_source( $entry, $source );
    _prepare_berkeley_db_source( $entry, $source );
    _prepare_cgi_source( $entry, $source );
    _prepare_class_accessor_lite_source( $entry, $source );
    _prepare_crypt_openssl_dsa_source( $entry, $source );
    _prepare_data_printer_source( $entry, $source );
    _prepare_extutils_f77_source( $entry, $source );
    _prepare_fcgi_source( $entry, $source );
    _prepare_file_remove_source( $entry, $source );
    _prepare_gd_source( $entry, $source );
    _prepare_http_server_simple_source( $entry, $source );
    _prepare_ipc_system_simple_source( $entry, $source );
    _prepare_portable_source( $entry, $source );
    _prepare_win32_clipboard_source( $entry, $source );
    _prepare_win32_guitest_source( $entry, $source );
    _prepare_win32_serialport_source( $entry, $source );

    if ( $entry->{name} eq 'IO-Socket-SSL-2.099' ) {
        my $psk = File::Spec->catfile( $source, 't', 'psk.t' );
        replace_once( $psk, <<'PSK_FORK_OLD', <<'PSK_FORK_NEW' );
if ($server_pid == 0) {
PSK_FORK_OLD
if ($server_pid == 0) {
    # Win32 pseudofork does not carry Net::SSLeay callback registrations.
    if ($^O eq 'MSWin32') {
        $server->configure_SSL({
            SSL_server => 1,
            SSL_cipher_list => 'PSK',
            SSL_psk => {
                'foo' => 'foobar',
                'io_socket_ssl' => 'barfoot',
                '' => pack('H*', 'deadbeef'),
            },
        }) or die $SSL_ERROR;
    }
PSK_FORK_NEW
        my $startssl = File::Spec->catfile( $source, 't', 'startssl.t' );
        replace_once( $startssl,
            <<'STARTSSL_SEND_OLD', <<'STARTSSL_SEND_NEW' );
    print $client "hannibal\n";
STARTSSL_SEND_OLD
    print $client "hannibal\n";
    my $ack = <$client>;
    die "missing server acknowledgement" unless defined $ack && $ack eq "received\n";
STARTSSL_SEND_NEW
        replace_once( $startssl, <<'STARTSSL_ACK_OLD', <<'STARTSSL_ACK_NEW' );
ok( "received client message" );
STARTSSL_ACK_OLD
ok( "received client message" );
print $csock "received\n";
STARTSSL_ACK_NEW
        my $protocol
            = File::Spec->catfile( $source, 't', 'protocol_version.t' );
        replace_once( $protocol,
            <<'PROTOCOL_CLIENT_OLD', <<'PROTOCOL_CLIENT_NEW' );
	return $cl->get_sslversion();
PROTOCOL_CLIENT_OLD
	my $negotiated = $cl->get_sslversion();
	my $ack = <$cl>;
	die "missing server acknowledgement" unless defined $ack && $ack eq "accepted\n";
	return $negotiated;
PROTOCOL_CLIENT_NEW
        replace_once( $protocol,
            <<'PROTOCOL_SERVER_OLD', <<'PROTOCOL_SERVER_NEW' );
    $XDEBUG && diag("SSL accept done");
PROTOCOL_SERVER_OLD
    $XDEBUG && diag("SSL accept done");
    print $cl "accepted\n";
PROTOCOL_SERVER_NEW
    }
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

sub _prepare_alien_libxml2_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Alien-Libxml2-0.20';
    my $test = File::Spec->catfile( $source, 't', 'alien_libxml2.t' );
    replace_once( $test, <<'ALIEN_XML_TEST_OLD', <<'ALIEN_XML_TEST_NEW' );
my $xs = do { local $/; <DATA> };
ALIEN_XML_TEST_OLD
# Keep the XS probe on the matching MSVC libxml2 import library and DLL.
if ($^O eq 'MSWin32' && $Config{ccname} eq 'cl') {
    require DynaLoader;
    my $native = $ENV{PERL_MSVC_LIBXML2_DLL}
        or die "Missing PERL_MSVC_LIBXML2_DLL";
    DynaLoader::dl_load_file($native) or die DynaLoader::dl_error();
    my $cflags = Alien::Libxml2->cflags;
    $cflags =~ tr{\\}{/};
    my $libs = Alien::Libxml2->libs;
    $libs =~ s/-L/-LIBPATH:/;
    $libs =~ s/-llibxml2/libxml2.lib/;
    $libs =~ tr{\\}{/};
    no warnings 'redefine';
    *Alien::Libxml2::cflags = sub { $cflags };
    *Alien::Libxml2::libs = sub { $libs };
    *Alien::Libxml2::libs_static = sub { $libs };
}

my $xs = do { local $/; <DATA> };
ALIEN_XML_TEST_NEW
    return;
}

sub _prepare_b_c_source {
    my ( $entry, $source, $root ) = @ARG;
    return if $entry->{name} ne 'B-C-1.58';
    my $patch = File::Spec->catfile( $root, 'patches',
        'B-C-1.58-msvc-relocatable.patch' );
    if ( !( -s $patch ) ) {
        croak "Missing B::C MSVC patch $patch";
    }
    my $relative = File::Spec->abs2rel( $source, $root );
    $relative =~ tr{\\}{/};
    local $ENV{GIT_CONFIG_COUNT} = 0;
    run_in( $root, 'git', 'apply', '--check', "--directory=$relative",
        $patch );
    run_in( $root, 'git', 'apply', "--directory=$relative", $patch );
    return;
}

sub _prepare_opcodes_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Opcodes-0.18';
    replace_once(
        File::Spec->catfile( $source, 'Makefile.PL' ),
        "sub depend { '\n",
        "sub depend { return q{} if \$^O eq 'MSWin32'; '\n"
    );
    return;
}

sub _prepare_b_lint_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'B-Lint-1.20';
    my $test = File::Spec->catfile( $source, 't', 'lint.t' );
    replace_once( $test, <<'B_LINT_OLD', <<'B_LINT_NEW' );
runlint 'bare-subs', 'sub bare(){1}; $x=[bare=>0]; $x=$y{bare}', <<'RESULT';
Bare sub name 'bare' interpreted as string at -e line 1
Bare sub name 'bare' interpreted as string at -e line 1
RESULT
B_LINT_OLD
runlint 'bare-subs', 'sub bare(){1}; $x=[bare=>0]; $x=$y{bare}', <<'RESULT';
Bare sub name 'bare' interpreted as string at -e line 1
RESULT
B_LINT_NEW
    return;
}

sub _prepare_berkeley_db_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'BerkeleyDB-0.67';
    my $test = File::Spec->catfile( $source, 't', 'util.pm' );
    replace_once( $test, <<'BERKELEY_DIR_OLD', <<'BERKELEY_DIR_NEW' );
        rmtree $dir if -e $dir ;
BERKELEY_DIR_OLD
        if (-e $dir) {
            for (1 .. 20) {
                my $errors;
                rmtree($dir, { error => \$errors });
                last unless -e $dir;
                select undef, undef, undef, 0.1;
            }
        }
BERKELEY_DIR_NEW
    return;
}

sub _prepare_cgi_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'CGI-5.02';
    my $test = File::Spec->catfile( $source, 't', 'taint.t' );
    replace_once( $test, <<'CGI_TAINT_OLD', <<'CGI_TAINT_NEW' );
use CGI::Cookie;

$CGI::LIST_CONTEXT_WARN = 0;
CGI_TAINT_OLD
use CGI::Cookie;

# CGI's Windows upload directory comes from TEMP. Validate it before
# exercising tainted request data so File::Temp can create the upload.
if ($^O eq 'MSWin32') {
    my $temp = $ENV{TEMP} || $ENV{TMP} || die "Missing temporary directory";
    $temp =~ /\A([A-Za-z]:[\\\/][^\x00-\x1f<>|"?*]+)\z/
        or die "Invalid temporary directory";
    $ENV{TEMP} = $1;
}

$CGI::LIST_CONTEXT_WARN = 0;
CGI_TAINT_NEW
    return;
}

sub _prepare_class_accessor_lite_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Class-Accessor-Lite-0.08';
    my $test = File::Spec->catfile( $source, 't', '00-base.t' );
    replace_once(
        $test,
        q{'K' cannot access the value of 'ro' on objects of class 'K' at t/00-base.t line },
        q{'K' cannot access the value of 'ro' on objects of class 'K' at t[/\\\\]00-base.t line }
    );
    replace_once(
        $test,
        q{'K' cannot alter the value of 'wo' on objects of class 'K' at t/00-base.t line },
        q{'K' cannot alter the value of 'wo' on objects of class 'K' at t[/\\\\]00-base.t line }
    );
    return;
}

sub _prepare_crypt_openssl_dsa_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Crypt-OpenSSL-DSA-0.20';
    my $xs = File::Spec->catfile( $source, 'DSA.xs' );
    open my $in, '<:raw', $xs or croak "Cannot read $xs: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$in>;
    close $in or croak "Cannot close $xs: $OS_ERROR";

    # OpenSSL's FILE* APIs require OPENSSL_Applink in the host executable on
    # Windows. Perl cannot supply that symbol to an XS extension; BIOs work
    # with OpenSSL's own CRT and preserve the same file operations.
    my $declarations = ( $body =~ s/FILE[[:space:]]+[*]f;/BIO *f;/gxms );
    my $opens
        = ( $body
            =~ s/fopen[(]filename,[[:space:]]*"([rw])"[)]/BIO_new_file(filename, "$1")/gxms
        );
    my $closes = ( $body =~ s/fclose[(]f[)];/BIO_free(f);/gxms );
    my $reads
        = ( $body
            =~ s/PEM_read_(DSAparams|DSA_PUBKEY|DSAPrivateKey)[(]/PEM_read_bio_$1(/gxms
        );
    my $writes
        = ( $body
            =~ s/PEM_write_(DSAparams|DSA_PUBKEY|DSAPrivateKey)[(]/PEM_write_bio_$1(/gxms
        );
    if (   $declarations != DSA_FILE_APIS
        || $opens != DSA_FILE_APIS
        || $closes != DSA_FILE_APIS
        || $reads != DSA_READ_APIS
        || $writes != DSA_READ_APIS )
    {
        croak "Unexpected OpenSSL DSA file API layout in $xs";
    }
    chmod WRITABLE_FILE_MODE, $xs
        or croak "Cannot make $xs writable: $OS_ERROR";
    write_file( $xs, $body );
    return;
}

sub _prepare_data_printer_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Data-Printer-1.002001';
    replace_once(
        File::Spec->catfile( $source, 't', '000.2-warn.t' ),
        'HA! at t/000.2-warn.t line 16.',
        'HA! at ' . DOLLAR_SIGN . '0 line 16.'
    );
    my $caller = File::Spec->catfile( $source, 't', '026-caller_message.t' );
    replace_once(
        $caller,
        q{'Printing in line 19 of t/026-caller_message.t: undef'},
        q{'Printing in line 19 of ' . } . DOLLAR_SIGN . q{0 . ': undef'}
    );
    replace_once(
        $caller,
        q{'undef Printing in line 26 of t/026-caller_message.t:'},
        q{'undef Printing in line 26 of ' . } . DOLLAR_SIGN . q{0 . ':'}
    );
    return;
}

sub _prepare_extutils_f77_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'ExtUtils-F77-1.26';
    my $test = File::Spec->catfile( $source, 't', 'require.t' );
    replace_once( $test, <<'F77_TEST_OLD', <<'F77_TEST_NEW' );
is $mod->testcompiler, 1, 'testcompiler method returns 1';

is $mod->runtimeok, 1, 'runtime libs found';
F77_TEST_OLD
SKIP: {
    skip 'Fortran compiler is not installed', 2 unless which $mod->compiler;
    is $mod->testcompiler, 1, 'testcompiler method returns 1';
    is $mod->runtimeok, 1, 'runtime libs found';
}
F77_TEST_NEW
    return;
}

sub _prepare_fcgi_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'FCGI-0.82';
    my $test = File::Spec->catfile( $source, 't', '02-unix_domain_socket.t' );
    replace_once( $test, <<'FCGI_UNIX_OLD', <<'FCGI_UNIX_NEW' );
} elsif ($^O eq 'MSWin32') {
    if ($ENV{CONTINUOUS_INTEGRATION}) {
        # https://github.com/Perl/perl5/issues/17429
        plan skip_all => 'Skipping on Windows CI';
    } else {
        # https://github.com/Perl/perl5/issues/17575
        if (! eval { socket(my $sock, PF_UNIX, SOCK_STREAM, 0) }) {
            plan skip_all => "AF_UNIX unavailable or disabled on this platform"
        }
    }
}

FCGI_UNIX_OLD
} elsif ($^O eq 'MSWin32') {
    plan skip_all => 'libfcgi does not support AF_UNIX on Windows';
}
FCGI_UNIX_NEW
    return;
}

sub _prepare_file_remove_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'File-Remove-1.61';
    my $test = File::Spec->catfile( $source, 't', '05_links.t' );
    replace_once( $test, <<'FILE_LINK_OLD', <<'FILE_LINK_NEW' );
plan( tests => 8 );
FILE_LINK_OLD
if ($^O eq 'MSWin32') {
    my $probe = catfile('t', 'linkprobe');
    unless (symlink(curdir(), $probe)) {
        plan(skip_all => "Windows symlink creation is not permitted: $!");
        exit(0);
    }
    unlink $probe or die "Cannot remove symlink probe: $!";
}

plan( tests => 8 );
FILE_LINK_NEW
    return;
}

sub _prepare_gd_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'GD-2.92';
    my $test = File::Spec->catfile( $source, 't', 'GD.t' );
    replace_once( $test, <<'GD_FONT_OLD', <<'GD_FONT_NEW' );
    for my $t (1..REGRESSION_TESTS) {
	my $gd   = eval "test${t}('$suffix')";
	if (!$gd) {
	    fail("unable to generate comparison image for test $t with $suffix: $@");
	} else {
	    ok(compare($gd,$t,$suffix), "image comparison test $t $suffix");
	}
    }
GD_FONT_OLD
    for my $t (1..REGRESSION_TESTS) {
        SKIP: {
            skip 'libgd built without FreeType font support', 1
                if $t == 7 && $^O eq 'MSWin32';
	    my $gd   = eval "test${t}('$suffix')";
	    if (!$gd) {
	        fail("unable to generate comparison image for test $t with $suffix: $@");
	    } else {
	        ok(compare($gd,$t,$suffix), "image comparison test $t $suffix");
	    }
        }
    }
GD_FONT_NEW
    return;
}

sub _prepare_http_server_simple_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'HTTP-Server-Simple-0.52';
    my $test = File::Spec->catfile( $source, 't', '04cgi.t' );
    replace_once( $test, <<'HTTP_HOST_OLD', <<'HTTP_HOST_NEW' );
              url => "url: http://$host:".$PORT,
HTTP_HOST_OLD
              url => "url: http://(?i:$host):".$PORT,
HTTP_HOST_NEW
    return;
}

sub _prepare_ipc_system_simple_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'IPC-System-Simple-1.30';
    my $test = File::Spec->catfile( $source, 't', '07_taint.t' );
    replace_once( $test, <<'IPC_TAINT_OLD', <<'IPC_TAINT_NEW' );
ok(! tainted($perl_path), '$perl_path is clean');
IPC_TAINT_OLD
if ($^O eq 'MSWin32') {
    $perl_path =~ /\A([A-Za-z]:[\\\/][^\x00-\x1f]+[.]exe)\z/i
        or die "Invalid Perl executable path";
    $perl_path = $1;
}

ok(! tainted($perl_path), '$perl_path is clean');
IPC_TAINT_NEW
    return;
}

sub _prepare_portable_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Portable-1.23';
    my $test = File::Spec->catfile( $source, 't', '05_minicpan.t' );
    my $old  = <<'PORTABLE_REMOTE_OLD';
my $object = CPAN::Mini::Portable->new(
	'local'  => 1,
	'remote' => 1,
);
isa_ok( $object, 'CPAN::Mini::Portable' );
is(
	$object->{remote},
	'http://cpan.strawberryperl.com/',
	'->remote ok',
);
PORTABLE_REMOTE_OLD
    my $new = <<'PORTABLE_REMOTE_NEW';
SKIP: {
    my $object = eval {
        CPAN::Mini::Portable->new('local' => 1, 'remote' => 1);
    };
    if (!$object && $@ =~ /unable to contact the remote mirror/) {
        skip 'The remote CPAN mirror is unavailable', 2;
    }
    die $@ if $@;
    isa_ok( $object, 'CPAN::Mini::Portable' );
    is($object->{remote}, 'http://cpan.strawberryperl.com/', '->remote ok');
}
PORTABLE_REMOTE_NEW
    $old =~ s/\n/\r\n/gxms;
    $new =~ s/\n/\r\n/gxms;
    replace_once( $test, $old, $new );
    return;
}

sub _prepare_win32_clipboard_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Win32-Clipboard-0.58';
    my $test = File::Spec->catfile( $source, 't', 'test.t' );
    my $old  = <<'CLIPBOARD_OLD';
print "ok 2\n";
CLIPBOARD_OLD
    chomp $old;
    my $new = <<'CLIPBOARD_PROBE';
print "ok 2\n";
sub clipboard_retry {
    my ($attempt) = @_;
    for (1 .. 10) {
        return 1 if eval { $attempt->() };
        select undef, undef, undef, 0.1;
    }
    return 0;
}
my $clipboard_probe = clipboard_retry(sub {
    $clip->Set("Win32::Clipboard test");
    return $clip->Get() eq "Win32::Clipboard test";
});
if (!$clipboard_probe) {
    for my $number (3 .. 9) {
        print "ok $number # skip clipboard unavailable in this session\n";
    }
    exit 0;
}

CLIPBOARD_PROBE
    $new =~ s/\n/\r\n/gxms;
    replace_once( $test, $old,                     $new );
    replace_once( $test, <<'CLIPBOARD_DIRECT_OLD', <<'CLIPBOARD_DIRECT_NEW' );
$clip->Set("Win32::Clipboard test");
$actual = $clip->Get();
print "not " unless $actual eq "Win32::Clipboard test";
print "ok 3\n";

print "not " unless $clip->IsText();
print "ok 4\n";

$clip->Empty();
print "not " unless $clip->Get() eq "";
print "ok 5\n";
CLIPBOARD_DIRECT_OLD
        print "not " unless clipboard_retry(
            sub {
                $clip->Set("Win32::Clipboard test");
                return $clip->Get() eq "Win32::Clipboard test";
            }
        );
        print "ok 3\n";

        print "not " unless clipboard_retry(
            sub {
                $clip->Set("Win32::Clipboard test");
                return $clip->IsText();
            }
        );
        print "ok 4\n";

        print "not " unless clipboard_retry(
            sub {
                $clip->Empty();
                return $clip->Get() eq "";
            }
        );
        print "ok 5\n";
CLIPBOARD_DIRECT_NEW
    replace_once( $test, <<'CLIPBOARD_TIED_OLD', <<'CLIPBOARD_TIED_NEW' );
$clip = "Win32::Clipboard test";
$actual = $clip;
print "not " unless $actual eq "Win32::Clipboard test";
print "ok 7\n";

tied($clip)->Empty();
print "not " unless $clip eq "";
print "ok 8\n";

$clip = "Win32::Clipboard test";
print "not " unless tied($clip)->IsText();
print "ok 9\n";
CLIPBOARD_TIED_OLD
        print "not " unless clipboard_retry(
            sub {
                $clip = "Win32::Clipboard test";
                return $clip eq "Win32::Clipboard test";
            }
        );
        print "ok 7\n";

        print "not " unless clipboard_retry(
            sub {
                tied($clip)->Empty();
                return $clip eq "";
            }
        );
        print "ok 8\n";

        print "not " unless clipboard_retry(
            sub {
                $clip = "Win32::Clipboard test";
                return tied($clip)->IsText();
            }
        );
        print "ok 9\n";
CLIPBOARD_TIED_NEW
    return;
}

sub _prepare_win32_guitest_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Win32-GuiTest-1.64';
    my $test = File::Spec->catfile( $source, 't', '01_basic.t' );
    my $new  = <<'GUI_TEST_INTERACTIVE';
#!perl -w
BEGIN {
    unless ($ENV{PERL_MSVC_GUI_TESTS}) {
        print "1..0 # Skip interactive Notepad test\n";
        exit;
    }
}

GUI_TEST_INTERACTIVE
    $new =~ s/\n/\r\n/gxms;
    replace_once( $test, '#!perl -w', $new );
    return;
}

sub _prepare_win32_serialport_source {
    my ( $entry, $source ) = @ARG;
    return if $entry->{name} ne 'Win32-SerialPort-0.22';
    my $test_dir = File::Spec->catdir( $source, 't' );
    for my $name (qw(test1.t test2.t test3.t test4.t)) {
        my $test = File::Spec->catfile( $test_dir, $name );
        my $old  = <<'SERIAL_WRITE_OLD';
is($ob->write($line), 180, 'write 180 characters');
SERIAL_WRITE_OLD
        chomp $old;
        my $new = <<'SERIAL_WRITE';
SKIP: {
    skip 'Set PERL_MSVC_SERIALPORT_HARDWARE for COM port I/O', 1
        unless $ENV{PERL_MSVC_SERIALPORT_HARDWARE};
    is($ob->write($line), 180, 'write 180 characters');
}
SERIAL_WRITE
        $new =~ s/\n/\r\n/gxms;
        replace_once( $test, $old, $new );
    }
    my $tied = File::Spec->catfile( $test_dir, 'test7.t' );
    my $old  = <<'SERIAL_PRINT_OLD';
$pass=print PORT $line;
is(0+$^E, 0, 'confirm no error');
$tock=$ob->get_tick_count;

is($pass, 1, 'PRINT method');
SERIAL_PRINT_OLD
    my $new = <<'SERIAL_PRINT_NEW';
$pass=print PORT $line;
SKIP: {
    skip 'Set PERL_MSVC_SERIALPORT_HARDWARE for COM port I/O', 1
        unless $ENV{PERL_MSVC_SERIALPORT_HARDWARE};
    is(0+$^E, 0, 'confirm no error');
}
$tock=$ob->get_tick_count;

SKIP: {
    skip 'Set PERL_MSVC_SERIALPORT_HARDWARE for COM port I/O', 1
        unless $ENV{PERL_MSVC_SERIALPORT_HARDWARE};
    is($pass, 1, 'PRINT method');
}
SERIAL_PRINT_NEW
    $old =~ s/\n/\r\n/gxms;
    $new =~ s/\n/\r\n/gxms;
    replace_once( $tied, $old, $new );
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
        replace_once(
            File::Spec->catfile( $source, 'Tcl.xs' ),
            "#define dlopen(libname, flags)\tLoadLibrary(libname)",
            '#define dlopen(libname, flags) LoadLibraryExA(libname, NULL, LOAD_WITH_ALTERED_SEARCH_PATH)'
        );
        replace_once(
            File::Spec->catfile( $source, 'Tcl.pm' ),
            DOLLAR_SIGN
                . q{DL_PATH = }
                . DOLLAR_SIGN
                . q{ENV{PERL_TCL_DL_PATH} || }
                . DOLLAR_SIGN
                . q{ENV{PERL_TCL_DLL} || "";},
            <<'PERL'
$DL_PATH = $ENV{PERL_TCL_DL_PATH} || $ENV{PERL_TCL_DLL} || do {
        my $module = __FILE__;
        $module =~ s{[\\/]lib[\\/]Tcl[.]pm\z}{/native/tcltk/bin/tcl91.dll}i
            or die "Cannot locate bundled Tcl library\n";
        $module =~ tr{/}{\\};
        $module;
    };
PERL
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
    my $short_temp
        = $entry->{name} eq 'PAR-Packer-1.064' && $OSNAME eq 'MSWin32'
        ? File::Spec->catdir( $ENV{SystemDrive} // 'C:', 'pmt' )
        : $ENV{TMPDIR};
    if ( $entry->{name} eq 'PAR-Packer-1.064' && $OSNAME eq 'MSWin32' ) {
        make_path($short_temp);
    }
    local $ENV{TMPDIR} = $short_temp;
    local $ENV{PERL_MM_NONINTERACTIVE}
        = $entry->{name} eq 'Term-ReadLine-Perl-1.0303'
        ? 1
        : $ENV{PERL_MM_NONINTERACTIVE};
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
        _make_test_and_install( $entry, $source, $arg, $run );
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

sub _make_test_and_install {
    my ( $entry, $source, $arg, $run ) = @ARG;
    my $devel = $entry->{name} eq 'Catalyst-Devel-1.42';
    if ($devel) {

        # Generated app tests load Module::Install::Catalyst from site/lib.
        $run->( $source, 'nmake', '/nologo', 'install' );
    }
    if ( $arg->{test} && $entry->{test} ) {
        $run->( $source, 'nmake', '/nologo', 'test' );
    }
    if ( !($devel) ) {
        $run->( $source, 'nmake', '/nologo', 'install' );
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
