package PerlMsvc::Build::CPAN;

use strict;
use warnings;

use Archive::Tar             ();
use Carp                     qw(croak);
use Cwd                      qw(abs_path getcwd);
use Digest::SHA              ();
use Encode                   qw(encode);
use Exporter                 qw(import);
use File::Basename           qw(basename dirname);
use File::Copy               qw(copy);
use File::Find               qw(find);
use File::Path               qw(make_path remove_tree);
use File::Spec               ();
use JSON::PP                 qw(decode_json);
use MIME::Base64             qw(encode_base64);
use PerlMsvc::Build::OpenSSL qw(bundle_net_ssleay_dlls);
use PerlMsvc::Build::Util    qw(replace_once);

our @EXPORT_OK = qw(install_locked_modules);

sub install_locked_modules {
    my (%arg) = @_;
    for my $key (qw(root stage target_perl work cache run)) {
        croak "Missing $key for CPAN installation" unless defined $arg{$key};
    }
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
        if ( $entry->{name} =~ /\ANet-SSLeay-/x ) {
            croak 'OpenSSL prefix required for Net::SSLeay'
                unless defined $arg{openssl_prefix};
            my $openssl_bin
                = File::Spec->catdir( $arg{openssl_prefix}, 'bin' );
            local $ENV{OPENSSL_PREFIX} = $arg{openssl_prefix};
            local $ENV{PATH} = $openssl_bin . ';' . ( $ENV{PATH} // q{} );
            _build_and_install( $entry, $source, \%arg, $run );
            bundle_net_ssleay_dlls(
                stage          => $arg{stage},
                openssl_prefix => $arg{openssl_prefix},
            );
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
    my $kind   = $entry->{native};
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
        $bundle  = sub {
            PerlMsvc::Build::FFI::bundle_dll(
                stage  => $arg->{stage},
                prefix => $prefix
            );
        };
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
    local %ENV = ( %ENV, %{ $options->{env} } );
    for my $name ( @{ $options->{unset_env} // [] } ) {
        delete $ENV{$name};
    }
    local $ENV{PATH}
        = File::Spec->catdir( $prefix,                'bin' ) . ';'
        . File::Spec->catdir( $prefix,                'lib' ) . ';'
        . File::Spec->catdir( $arg->{openssl_prefix}, 'bin' ) . ';'
        . ( $ENV{PATH} // q{} );
    _build_and_install( $entry, $source, $arg, $run,
        $options->{makefile_args} );
    $bundle->();
    return;
}

sub _prepare_source {
    my ( $entry, $source, $root ) = @_;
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
    if ( exists $entry->{native} ) {
        croak "Unsupported native client for $entry->{name}"
            unless $entry->{native} eq 'postgresql'
            || $entry->{native} eq 'mysql'
            || $entry->{native} eq 'expat'
            || $entry->{native} eq 'libffi'
            || $entry->{native} eq 'zlib';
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
    my $perl       = $arg->{target_perl};
    my $target_bin = dirname($perl);
    local $ENV{PATH} = $target_bin . ';' . ( $ENV{PATH} // q{} );
    if ( -f File::Spec->catfile( $source, 'Makefile.PL' ) ) {
        $run->(
            $source, $perl, 'Makefile.PL', 'INSTALLDIRS=site',
            @{ $entry->{makefile_args} // [] },
            @{ $extra_args // [] }
        );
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
    make_path($dest) if @names;
    for my $name (@names) {
        my $from = File::Spec->catfile( $source, $name );
        next unless -f $from;
        my $to = File::Spec->catfile( $dest, basename($name) );
        if ( -f $to ) {
            chmod 0644, $to or croak "Cannot make $to writable: $!";
        }
        copy( $from, $to ) or croak "Cannot copy $from to $to: $!";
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
