package PerlMsvc::Build::CPAN;

use strict;
use warnings;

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
    my (%arg) = @_;
    for my $key (qw(root out stage target_perl work cache run)) {
        croak "Missing $key for CPAN installation" unless defined $arg{$key};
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
            next unless $entry->{name} eq $arg{resume};
            $resuming = 0;
        }
        my $archive = _cached_archive( $entry, \%arg );
        my $source  = _extract( $archive, $entry, $work );
        _prepare_source( $entry, $source, $arg{root} );
        print "CPAN: $entry->{name}\n";
        local $ENV{SKIP_WIN32_GUI_GRID} = 1
            if $entry->{name} eq 'Win32-GUI-1.14';
        if ( $entry->{name}
            =~ /\A(?:Net-SSLeay|Crypt-OpenSSL-[A-Za-z0-9_-]+|Crypt-SSLeay)-/x
            )
        {
            croak "OpenSSL prefix required for $entry->{name}"
                unless defined $arg{openssl_prefix};
            my $openssl_bin
                = File::Spec->catdir( $arg{openssl_prefix}, 'bin' );
            my $openssl_include
                = File::Spec->catdir( $arg{openssl_prefix}, 'include' );
            my $openssl_lib
                = File::Spec->catdir( $arg{openssl_prefix}, 'lib' );
            local $ENV{OPENSSL_PREFIX}  = $arg{openssl_prefix};
            local $ENV{OPENSSL_INCLUDE} = $openssl_include;
            local $ENV{OPENSSL_LIB}     = $openssl_lib;
            local $ENV{LIB}  = $openssl_lib . ';' . ( $ENV{LIB}  // q{} );
            local $ENV{PATH} = $openssl_bin . ';' . ( $ENV{PATH} // q{} );
            _build_and_install( $entry, $source, \%arg, $run );

            if ( $entry->{name} =~ /\ANet-SSLeay-/x ) {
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
    croak "Unknown resume distribution $arg{resume}" if $resuming;
    _remove_install_metadata( $arg{stage} );
    my $license_dir = File::Spec->catdir( $arg{stage}, 'licenses', 'cpan' );
    make_path($license_dir);
    copy( $lock_file, File::Spec->catfile( $license_dir, 'lock.json' ) )
        or croak "Cannot copy CPAN lock to $license_dir: $!";
    return;
}

sub _build_native_entry {
    my ( $entry, $source, $arg, $run ) = @_;
    my $kind = $entry->{native};
    return _build_external_native_entry( $entry, $source, $arg, $run )
        if exists $EXTERNAL_NATIVE{$kind};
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
            chmod 0644, $alias
                or croak "Cannot make FFI::Raw import alias writable: $!"
                if -f $alias;
            copy( $import, $alias )
                or croak "Cannot create FFI::Raw import alias $alias: $!";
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
    my (%arg) = @_;
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                push @xs, $File::Find::name
                    if $File::Find::name
                    =~ m{[\\/]auto[\\/]FFI[\\/]Raw[\\/]Raw\.dll\z}ix;
            }
        },
        $arg{stage}
    );
    croak 'Expected one FFI::Raw XS DLL, found ' . scalar @xs
        unless @xs == 1;
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libffi-8.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libffi-8.dll' );
    chmod 0644, $dest
        or croak "Cannot make FFI::Raw DLL writable: $!"
        if -f $dest;
    copy( $source, $dest ) or croak "Cannot bundle FFI::Raw DLL $dest: $!";
    return;
}

sub _bundle_crypt_openssl_dlls {
    my (%arg) = @_;
    my $name = $arg{entry}{name};
    my @module_parts;
    if ( $name =~ /\ACrypt-OpenSSL-([A-Za-z0-9_]+)-[0-9]/x ) {
        @module_parts = ( 'Crypt', 'OpenSSL', $1 );
    }
    elsif ( $name =~ /\ACrypt-SSLeay-[0-9]/x ) {
        @module_parts = ( 'Crypt', 'SSLeay' );
    }
    else {
        croak "Unexpected OpenSSL XS distribution $name";
    }
    my $auto = File::Spec->catdir( $arg{stage}, 'site', 'lib', 'auto',
        @module_parts );
    croak "Missing installed OpenSSL XS directory $auto" unless -d $auto;
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                my $basename = basename($File::Find::name);
                push @xs, $File::Find::name
                    if $basename =~ /\.dll\z/ix
                    && $basename !~ /\Alib(?:crypto|ssl)-3-x64\.dll\z/ix;
            }
        },
        $auto
    );
    croak "Expected installed OpenSSL XS DLL for $name, found " . scalar @xs
        unless @xs == 1;
    my $destination = dirname( $xs[0] );
    for my $dll (qw(libcrypto-3-x64.dll libssl-3-x64.dll)) {
        my $from = File::Spec->catfile( $arg{openssl_prefix}, 'bin', $dll );
        my $to   = File::Spec->catfile( $destination, $dll );
        croak "Missing pinned OpenSSL DLL $from" unless -s $from;
        chmod 0644, $to or croak "Cannot make $to writable: $!" if -f $to;
        copy( $from, $to ) or croak "Cannot bundle $from beside $xs[0]: $!";
    }
    return;
}

sub _build_external_native_entry {
    my ( $entry, $source, $arg, $run ) = @_;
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
    my ($stage) = @_;
    my $module
        = File::Spec->catfile( $stage, 'site', 'lib', 'Alien', 'GMP.pm' );
    open my $fh, '<:raw', $module or croak "Cannot read $module: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $module: $!";
    if ( index( $body, 'sub _msvc_gmp_sdk_path' ) >= 0 ) {
        return if index( $body, '__GMP_LIBGMP_DLL=1' ) >= 0;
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
    replace_once( $module, q{our $VERSION = '1.16'; # VERSION},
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
    my ($stage) = @_;
    my $module = File::Spec->catfile( $stage, 'site', 'lib',
        'Alien', 'Base', 'Wrapper.pm' );
    open my $fh, '<:raw', $module or croak "Cannot read $module: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $module: $!";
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
    my ( $entry, $source ) = @_;
    if ( $entry->{name} eq 'Alien-GMP-1.16' ) {
        replace_once(
            File::Spec->catfile( $source, 'alienfile' ),
            ") for ({ libs => '-lgmp', cflags => '' }, { libs => '-lgmp', cflags => '-I/usr/include/gmp' });",
            ") for ({ libs => 'gmp.lib', cflags => '' });"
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
            q{our $LIBS = $args{ LIBS } || "-lmpfr -lgmp";},
            q{our $LIBS = $args{ LIBS } || "mpfr.lib gmp.lib";}
        );
        replace_once(
            $makefile,
            q{my $libs_opt = [ '-lmpfr -lgmp -lquadmath' ];},
            q{my $libs_opt = [ 'mpfr.lib gmp.lib' ];}
        );
        replace_once(
            File::Spec->catfile( $source, 'Prec', 'Makefile.PL' ),
            q{'LIBS' => $LIBS,},
            q{'LIBS' => ['mpfr.lib gmp.lib'],}
        );
        replace_once(
            File::Spec->catfile( $source, 'Random', 'Makefile.PL' ),
            q{'LIBS'     => $LIBS,},
            q{'LIBS'     => ['mpfr.lib gmp.lib'],}
        );
    }
    if ( $entry->{name} eq 'Math-MPC-1.43' ) {
        for my $dir ( q{}, qw(Ball Radius) ) {
            replace_once(
                File::Spec->catfile( $source, $dir, 'Makefile.PL' ),
                q{my $libopts = '-lmpc -lmpfr -lgmp';},
                q{my $libopts = 'mpc.lib mpfr.lib gmp.lib';}
            );
        }
        replace_once(
            File::Spec->catfile( $source, 'Constant', 'Makefile.PL' ),
            q{'LIBS'     => $LIBS,},
            q{'LIBS'     => ['mpc.lib mpfr.lib gmp.lib'],}
        );
    }
    return;
}

sub _run_native_build {
    my (%arg)   = @_;
    my $options = $arg{options};
    my $prefix  = $arg{prefix};
    my $build   = $arg{build};
    local %ENV = ( %ENV, %{ $options->{env} } );
    for my $name ( @{ $options->{unset_env} // [] } ) {
        delete $ENV{$name};
    }
    local $ENV{PATH}
        = File::Spec->catdir( $prefix,                  'bin' ) . ';'
        . File::Spec->catdir( $prefix,                  'lib' ) . ';'
        . File::Spec->catdir( $build->{openssl_prefix}, 'bin' ) . ';'
        . ( $ENV{PATH} // q{} );
    _build_and_install( $arg{entry}, $arg{source}, $build, $arg{run},
        $options->{makefile_args} );
    $arg{bundle}->();
    return;
}

sub _prepare_source {
    my ( $entry, $source, $root ) = @_;
    _prepare_gui_source( $entry, $source );
    if ( $entry->{name} eq 'Module-Pluggable-6.4' ) {

        # NMAKE passes the unquoted slash path as a directory to perl.exe.
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            '$(PERL) installscripts/remove_stale_core_copies.pl',
            '$(PERL) "installscripts/remove_stale_core_copies.pl"'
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
            "sub MY::postamble { <<'<<' }",
            "sub MY::postamble { return q{} if \$^O eq 'MSWin32'; <<'<<' }"
        );
    }
    if ( $entry->{name} eq 'PAR-Packer-1.064' ) {
        replace_once(
            File::Spec->catfile( $source, 'myldr', 'Makefile.PL' ),
            'my $ldflags = "$lddebug$pldflags $perl58lib";',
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
            q{  LIBS => [openssl_lib_paths(). $libs],},
            q{  LIBS => $^O eq 'MSWin32' ? ["-L$ENV{OPENSSL_LIB} -lssl -lcrypto"] : [openssl_lib_paths(). $libs],}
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
        unlink $generated
            or croak "Cannot remove stale $generated: $!"
            if -f $generated;
    }
    return;
}

sub _prepare_gui_source {
    my ( $entry, $source ) = @_;
    if ( $entry->{name} eq 'Tcl-1.54' ) {
        replace_once(
            File::Spec->catfile( $source, 'Makefile.PL' ),
            'my $tclcfg = `$tclsh tclcfg.tcl`;',
            'my $tclcfg = `"$tclsh" tclcfg.tcl`;'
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
            "BUILD_TOOLS  => './build_tools'",
            "BUILD_TOOLS  => 'build_tools'"
        );
        for my $tool (qw(doReadme doPodDocs doHTMLDocs)) {
            replace_once(
                $makefile,
                '$(PERL) -I$(BUILD_TOOLS) $(BUILD_TOOLS)/' . $tool . '.pl',
                '$(PERL) "-I$(BUILD_TOOLS)" "$(BUILD_TOOLS)/'
                    . $tool . '.pl"'
            );
        }
    }
    return;
}

sub _prepare_ppm_source {
    my ($source) = @_;
    my $module = File::Spec->catfile( $source, 'lib', 'PPM.pm' );
    replace_once(
        $module,
        q{$options{'BUILDDIR'} = $elem->{BUILDDIR};},
        q{$options{'BUILDDIR'} = $elem->{BUILDDIR} || File::Spec->tmpdir;}
    );
    my $config = File::Spec->catfile( $source, 'ppm.xml' );
    croak "Missing PPM config template $config" unless -f $config;
    open my $fh, '>:raw', $config or croak "Cannot write $config: $!";
    print {$fh} <<'PPM_CONFIG' or croak "Cannot write $config: $!";
<PPMCONFIG>
    <PPMVER>2,1,9,0</PPMVER>
    <PLATFORM CPU="x64" OSVALUE="MSWin32" OSVERSION="10,0,0,0" />
    <OPTIONS BUILDDIR="" CLEAN="1" CONFIRM="1" DOWNLOADSTATUS="16384" FORCEINSTALL="0" IGNORECASE="1" MORE="24" ROOT="" TRACE="0" TRACEFILE="PPM.LOG" VERBOSE="0" />
    <PPMPRECIOUS>PPM</PPMPRECIOUS>
</PPMCONFIG>
PPM_CONFIG
    close $fh or croak "Cannot close $config: $!";
    return;
}

sub _read_lock {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) }
        or croak "Invalid CPAN lock $path: $@";
    croak 'CPAN lock needs a distributions array'
        unless ref $lock->{distributions} eq 'ARRAY';
    my %seen;

    for my $entry ( @{ $lock->{distributions} } ) {
        _validate_lock_entry($entry);
        croak "Duplicate CPAN distribution $entry->{name}"
            if $seen{ $entry->{name} }++;
    }
    return $lock;
}

sub _validate_lock_entry {
    my ($entry) = @_;
    croak 'Invalid CPAN lock entry' unless ref $entry eq 'HASH';
    for my $key (qw(name archive url sha256)) {
        croak "Missing $key in CPAN lock" unless defined $entry->{$key};
    }
    croak "Unsafe CPAN distribution name $entry->{name}"
        unless $entry->{name} =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z/x;
    croak "Invalid CPAN URL $entry->{url}"
        unless $entry->{url} =~ m{\Ahttps://cpan\.metacpan\.org/}x;
    croak "Invalid SHA-256 for $entry->{name}"
        unless $entry->{sha256} =~ /\A[0-9a-f]{64}\z/x;
    croak "Unsafe archive name $entry->{archive}"
        unless $entry->{archive}
        =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\.(?:tar\.gz|tgz)\z/x;
    croak "Archive name differs from URL for $entry->{name}"
        unless $entry->{url} =~ m{/\Q$entry->{archive}\E\z}x;
    _validate_makefile_args($entry) if exists $entry->{makefile_args};
    _validate_native_kind($entry)   if exists $entry->{native};
    _validate_notice_files($entry)  if exists $entry->{notice_files};
    _validate_scripts($entry)       if exists $entry->{scripts};
    return;
}

sub _validate_notice_files {
    my ($entry) = @_;
    croak "Invalid notice files for $entry->{name}"
        unless ref $entry->{notice_files} eq 'ARRAY';
    for my $relative ( @{ $entry->{notice_files} } ) {
        croak "Unsafe notice file $relative for $entry->{name}"
            unless $relative
            =~ m{\A[A-Za-z0-9_.+-]+(?:/[A-Za-z0-9_.+-]+)*\z}x;
        croak "Unsafe notice file $relative for $entry->{name}"
            if $relative =~ m{(?:\A|/)\.\.?(?:/|\z)}x;
    }
    return;
}

sub _validate_native_kind {
    my ($entry) = @_;
    my %allowed = map { $_ => 1 } qw(postgresql mysql expat libffi zlib);
    $allowed{$_} = 1 for keys %EXTERNAL_NATIVE;
    croak "Unsupported native client for $entry->{name}"
        unless $allowed{ $entry->{native} };
    return;
}

sub _validate_scripts {
    my ($entry) = @_;
    croak "Invalid scripts list for $entry->{name}"
        unless ref $entry->{scripts} eq 'ARRAY';
    for my $script ( @{ $entry->{scripts} } ) {
        croak "Unsafe script name for $entry->{name}"
            unless $script =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z/x;
    }
    return;
}

sub _validate_makefile_args {
    my ($entry) = @_;
    croak "Invalid Makefile.PL arguments for $entry->{name}"
        unless ref $entry->{makefile_args} eq 'ARRAY';
    for my $argument ( @{ $entry->{makefile_args} } ) {
        croak "Invalid Makefile.PL argument for $entry->{name}"
            if ref $argument || $argument =~ /[\r\n\x00]/x;
    }
    return;
}

sub _cached_archive {
    my ( $entry, $arg ) = @_;
    my $archive
        = File::Spec->catfile( $arg->{cache}, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$$";
    unlink $temp if -e $temp;
    my $url = $entry->{url};
    my $script
        = "\$ErrorActionPreference = 'Stop'; \$ProgressPreference = 'SilentlyContinue'; "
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
            or croak "Cannot cache $archive: $!";
    } or do {
        my $error = $@;
        unlink $temp if -f $temp;
        croak $error;
    };
    return $archive;
}

sub _ps_quote {
    my ($value) = @_;
    $value =~ s/'/''/gx;
    return "'$value'";
}

sub _check_hash {
    my ( $path, $want ) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    my $got = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $!";
    croak "SHA-256 mismatch for $path: expected $want, got $got"
        unless $got eq $want;
    return;
}

sub _extract {
    my ( $archive, $entry, $work ) = @_;
    my $target = File::Spec->catdir( $work, $entry->{name} );
    _remove_owned_tree( $target, $work );
    make_path($target);
    my $tar = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read CPAN archive $archive";
    my %roots;
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        croak "Unsafe path $name in $archive"
            if $name =~ m{\A[/\\]}x
            || $name =~ m{[\\]}x
            || $name =~ m{\A[A-Za-z]:}x
            || $name =~ m{(?:\A|/)\.\.(?:/|\z)}x;
        croak "Unsafe link $name in $archive"
            if $item->is_symlink || $item->is_hardlink;
        my ($top) = split m{/}x, $name;
        $roots{$top} = 1 if length $top;
    }
    croak "Archive $archive must have one top-level directory"
        unless keys(%roots) == 1;
    my ($root_name) = keys %roots;
    my $before = getcwd();
    chdir $target or croak "Cannot enter $target: $!";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $@;
    chdir $before or croak "Cannot return to $before: $!";
    croak $error unless $okay;
    my $source = File::Spec->catdir( $target, $root_name );
    croak "Archive did not create $source" unless -d $source;
    return $source;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve CPAN work directory: $tree"
        unless defined $work_path && defined $tree_path;
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    croak "Refusing to remove path outside CPAN work directory: $tree"
        unless index( lc $tree_path, lc( $work_path . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

sub _build_and_install {
    my ( $entry, $source, $arg, $run, $extra_args ) = @_;
    local %ENV = %ENV;
    _clear_host_perl_env();
    my $perl       = $arg->{target_perl};
    my $target_bin = dirname($perl);
    local $ENV{PATH} = $target_bin . ';' . ( $ENV{PATH} // q{} );
    if ( -f File::Spec->catfile( $source, 'Makefile.PL' ) ) {
        my @source_include
            = -d File::Spec->catdir( $source, 'inc' ) ? ('-I.') : ();
        $run->(
            $source, $perl, @source_include, 'Makefile.PL',
            'INSTALLDIRS=site',
            @{ $entry->{makefile_args} // [] },
            @{ $extra_args // [] }
        );
        PerlMsvc::Build::Graphics::prepare_generated_makefile(
            source => $source )
            if ( $entry->{native} // q{} ) eq 'libgd';
        if ( $entry->{name} eq 'Crypt-Twofish-2.18' ) {
            $run->( $source, $perl, '-I.', 'tab/tables.pl' );
            croak "Crypt::Twofish table generator did not create tables.h"
                unless -s File::Spec->catfile( $source, 'tables.h' );
        }
        if ( $entry->{name} eq 'Unicode-LineBreak-2019.001' ) {
            my $sombok_lib = File::Spec->catdir( $source, 'sombok', 'lib' );
            croak "Missing bundled sombok source $sombok_lib"
                unless -d $sombok_lib;
            make_path( File::Spec->catdir( $sombok_lib, 'lib' ) );
        }
        $run->( $source, 'nmake', '/nologo' );
        $run->( $source, 'nmake', '/nologo', 'test' )
            if $arg->{test} && $entry->{test};
        $run->( $source, 'nmake', '/nologo', 'install' );
    }
    elsif ( -f File::Spec->catfile( $source, 'Build.PL' ) ) {
        $run->( $source, $perl, 'Build.PL', '--installdirs', 'site' );
        $run->( $source, $perl, 'Build' );
        $run->( $source, $perl, 'Build', 'test' )
            if $arg->{test} && $entry->{test};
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
    my ( $entry, $source, $stage ) = @_;
    opendir my $dh, $source or croak "Cannot list $source: $!";
    my @names
        = grep {/\A(?:LICENSE|LICENCE|COPYING|Artistic)(?:[._-].*)?\z/ix}
        readdir $dh;
    unless (@names) {
        rewinddir $dh;
        @names = grep {/\AREADME(?:[._-].*)?\z/ix} readdir $dh;
    }
    closedir $dh or croak "Cannot close $source: $!";
    my $dest
        = File::Spec->catdir( $stage, 'licenses', 'cpan', $entry->{name} );
    make_path($dest) if @names || @{ $entry->{notice_files} // [] };
    for my $name (@names) {
        my $from = File::Spec->catfile( $source, $name );
        next unless -f $from;
        my $to = File::Spec->catfile( $dest, basename($name) );
        if ( -f $to ) {
            chmod 0644, $to or croak "Cannot make $to writable: $!";
        }
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
    }
    for my $relative ( @{ $entry->{notice_files} // [] } ) {
        my @parts = split m{/}x, $relative;
        my $from  = File::Spec->catfile( $source, @parts );
        croak "Missing required notice $from" unless -s $from;
        my $to = File::Spec->catfile( $dest, @parts );
        make_path( dirname($to) );
        chmod 0644, $to or croak "Cannot make $to writable: $!"
            if -f $to;
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
    }
    return;
}

sub _verify_scripts {
    my ( $entry, $stage ) = @_;
    for my $script ( @{ $entry->{scripts} // [] } ) {
        my @candidates = (
            File::Spec->catfile( $stage, 'bin',  "$script.bat" ),
            File::Spec->catfile( $stage, 'site', 'bin', "$script.bat" ),
        );
        croak "Missing bundled launcher $script.bat for $entry->{name}"
            unless grep { -s $_ } @candidates;
    }
    return;
}

sub _remove_install_metadata {
    my ($stage) = @_;
    my $site = File::Spec->catdir( $stage, 'site' );
    return unless -d $site;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                my $name = basename($File::Find::name);
                return
                    unless $name eq '.packlist' || $name eq 'perllocal.pod';
                chmod 0644, $File::Find::name
                    or croak "Cannot make $File::Find::name writable: $!";
                unlink $File::Find::name
                    or croak "Cannot remove $File::Find::name: $!";
            }
        },
        $site
    );
    my $perllocal = File::Spec->catfile( $stage, 'lib', 'perllocal.pod' );
    if ( -f $perllocal ) {
        chmod 0644, $perllocal
            or croak "Cannot make $perllocal writable: $!";
        unlink $perllocal or croak "Cannot remove $perllocal: $!";
    }
    return;
}

1;
