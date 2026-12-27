package PerlMsvc::Build::Database;

use strict;
use warnings;

use Carp                  qw(croak);
use Cwd                   qw(abs_path);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Basename        qw(basename dirname);
use File::Copy            qw(copy);
use File::Find            qw(find);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use IO::Uncompress::Unzip qw($UnzipError);
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);

our @EXPORT_OK = qw(prepare_clients dbd_build_options bundle_database_dlls);

my @OPENSSL_DLLS = qw(libcrypto-3-x64.dll libssl-3-x64.dll);
my %CLIENT_FILES = (
    postgresql => [
        qw(bin/libpq.dll bin/libintl-8.dll bin/libiconv-2.dll bin/pg_config.exe lib/libpq.lib server_license.txt commandlinetools_3rd_party_licenses.txt)
    ],
    mysql => [qw(lib/libmysql.dll lib/libmysql.lib LICENSE README)],
);

sub prepare_clients {
    my (%arg) = @_;
    for my $key (qw(root out stage openssl_prefix run)) {
        croak "Missing $key for database client preparation"
            unless defined $arg{$key};
    }
    croak 'run must be a code reference' unless ref $arg{run} eq 'CODE';

    my $lock_file = File::Spec->catfile( $arg{root}, 'native-lock.json' );
    my $lock      = _read_lock($lock_file);
    my $cache     = File::Spec->catdir( $arg{out}, 'native-cache' );
    my $work      = File::Spec->catdir( $arg{out}, 'work', 'native' );
    make_path( $cache, $work );
    my %prefixes;

    for my $entry ( @{ $lock->{clients} } ) {
        my $archive = _cached_archive( $entry, $cache, \%arg );
        my $prefix  = File::Spec->catdir( $work, $entry->{id} );
        _remove_owned_tree( $prefix, $work );
        make_path($prefix);
        _extract_client( $archive, $entry, $prefix );
        _check_client( $entry->{id}, $prefix );
        _stage_license( $entry->{id}, $prefix, $arg{stage} );
        $prefixes{ $entry->{id} } = $prefix;
    }
    _write_mysql_config( $prefixes{mysql} );
    my $licenses = File::Spec->catdir( $arg{stage}, 'licenses', 'native' );
    make_path($licenses);
    copy( $lock_file, File::Spec->catfile( $licenses, 'lock.json' ) )
        or croak "Cannot copy native lock to $licenses: $!";
    return \%prefixes;
}

sub dbd_build_options {
    my (%arg)  = @_;
    my $kind   = $arg{kind}   // croak 'Missing database kind';
    my $prefix = $arg{prefix} // croak 'Missing database client prefix';
    _check_client( $kind, $prefix );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );

    if ( $kind eq 'postgresql' ) {
        return {
            env => {
                POSTGRES_HOME       => $prefix,
                POSTGRES_INCLUDE    => $include,
                POSTGRES_LIB        => $lib,
                PERL_MM_USE_DEFAULT => 1,
            },
            makefile_args => [],
        };
    }
    if ( $kind eq 'mysql' ) {
        my $cflags = qq{-I"$include"};
        my $libs   = qq{-L"$lib" -llibmysql};
        return {
            env => {
                DBD_MYSQL_CONFIG =>
                    File::Spec->catfile( $prefix, 'bin', 'mysql_config.bat' ),
                DBD_MYSQL_CFLAGS  => $cflags,
                DBD_MYSQL_LIBS    => $libs,
                DBD_MYSQL_VERSION => '8.4.13.1',
            },
            makefile_args => [],
        };
    }
    croak "Unsupported database client $kind";
}

sub bundle_database_dlls {
    my (%arg) = @_;
    for my $key (qw(kind stage prefix openssl_prefix)) {
        croak "Missing $key for database DLL bundling"
            unless defined $arg{$key};
    }
    my $kind    = $arg{kind};
    my %xs_name = ( postgresql => 'Pg', mysql => 'mysql' );
    croak "Unsupported database client $kind" unless $xs_name{$kind};
    my @xs_dlls;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                my $name = $xs_name{$kind};
                push @xs_dlls, $File::Find::name
                    if $File::Find::name
                    =~ m{[\\/]auto[\\/]DBD[\\/]\Q$name\E[\\/]\Q$name\E\.dll\z}ix;
            }
        },
        $arg{stage}
    );
    croak "Expected one DBD::$xs_name{$kind} XS DLL, found "
        . scalar @xs_dlls
        unless @xs_dlls == 1;
    my $destination = dirname( $xs_dlls[0] );
    my @files
        = $kind eq 'postgresql'
        ? qw(libpq.dll libintl-8.dll libiconv-2.dll)
        : qw(libmysql.dll);
    my $source_dir = $kind eq 'postgresql' ? 'bin' : 'lib';

    for my $name (@files) {
        my $source = File::Spec->catfile( $arg{prefix}, $source_dir, $name );
        _copy_required( $source, File::Spec->catfile( $destination, $name ) );
    }
    for my $name (@OPENSSL_DLLS) {
        my $source
            = File::Spec->catfile( $arg{openssl_prefix}, 'bin', $name );
        _copy_required( $source, File::Spec->catfile( $destination, $name ) );
    }
    return $destination;
}

sub _read_lock {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $@";
    croak 'Native lock needs a clients array'
        unless ref $lock->{clients} eq 'ARRAY';
    my %seen;

    for my $entry ( @{ $lock->{clients} } ) {
        croak 'Invalid native lock entry' unless ref $entry eq 'HASH';
        for my $key (
            qw(id version archive architecture provider root sha256 url))
        {
            croak "Missing $key in native lock"
                unless defined $entry->{$key};
        }
        my $id = $entry->{id};
        croak "Unsupported native client $id"
            unless $id eq 'postgresql' || $id eq 'mysql';
        croak "Duplicate native client $id" if $seen{$id}++;
        croak "Wrong architecture for $id"
            unless $entry->{architecture} eq 'x64';
        croak "Unsafe archive name $entry->{archive}"
            unless $entry->{archive}
            =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\.zip\z/x;
        croak "Unsafe archive root $entry->{root}"
            unless $entry->{root} =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z/x;
        croak "Invalid SHA-256 for $id"
            unless $entry->{sha256} =~ /\A[0-9a-f]{64}\z/x;
        my $host
            = $id eq 'postgresql'
            ? 'get.enterprisedb.com'
            : 'cdn.mysql.com';
        croak "Invalid URL for $id"
            unless $entry->{url}
            =~ m{\Ahttps://\Q$host\E/.*/\Q$entry->{archive}\E\z}x;
    }
    croak 'Native lock must pin PostgreSQL and MySQL'
        unless $seen{postgresql} && $seen{mysql};
    return $lock;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @_;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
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
            $arg->{root},      'powershell.exe',  '-NoProfile',
            '-NonInteractive', '-EncodedCommand', $encoded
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
    my ( $path, $wanted ) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    my $got = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $!";
    croak "SHA-256 mismatch for $path: expected $wanted, got $got"
        unless $got eq $wanted;
    return;
}

sub _extract_client {
    my ( $archive, $entry, $prefix ) = @_;
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my %required = map { $_ => 1 } @{ $CLIENT_FILES{ $entry->{id} } };
    for ( ;; ) {
        my $name = $reader->getHeaderInfo->{Name};
        croak "Unsafe ZIP entry $name in $archive"
            if $name =~ m{(?:\A[/\\]|\A[A-Za-z]:|\\|(?:\A|/)\.\.(?:/|\z))}x;
        my $root = $entry->{root};
        if ( $name =~ m{\A\Q$root\E/(.+)\z}x ) {
            my $relative = $1;
            my $include  = $relative =~ m{\Ainclude/.+[^/]\z}x;
            if ( $required{$relative} || $include ) {
                my $path
                    = File::Spec->catfile( $prefix, split m{/}x, $relative );
                make_path( dirname($path) );
                my $data;
                open my $fh, '>:raw', $path
                    or croak "Cannot create $path: $!";
                while (1) {
                    my $size = $reader->read($data);
                    croak "ZIP read error in $archive: $UnzipError"
                        if $size < 0;
                    last if $size == 0;
                    print {$fh} $data or croak "Cannot write $path: $!";
                }
                close $fh or croak "Cannot close $path: $!";
                delete $required{$relative};
            }
        }
        last unless $reader->nextStream();
    }
    croak "Missing native archive entries in $archive: "
        . join( ', ', sort keys %required )
        if %required;
    return;
}

sub _check_client {
    my ( $kind, $prefix ) = @_;
    croak "Unsupported database client $kind"
        unless exists $CLIENT_FILES{$kind};
    my @files
        = $kind eq 'postgresql'
        ? qw(bin/libpq.dll lib/libpq.lib include/libpq-fe.h bin/pg_config.exe)
        : qw(lib/libmysql.dll lib/libmysql.lib include/mysql.h);
    for my $name (@files) {
        my $path = File::Spec->catfile( $prefix, split m{/}x, $name );
        croak "Missing native client file $path" unless -s $path;
    }
    return;
}

sub _write_mysql_config {
    my ($prefix) = @_;
    my $bin = File::Spec->catdir( $prefix, 'bin' );
    make_path($bin);
    my $path = File::Spec->catfile( $bin, 'mysql_config.bat' );
    open my $fh, '>:raw', $path or croak "Cannot create $path: $!";
    print {$fh} "\@echo off\r\nif \"%~1\"==\"--version\" echo 8.4.13.1\r\n"
        or croak "Cannot write $path: $!";
    close $fh or croak "Cannot close $path: $!";
    return;
}

sub _stage_license {
    my ( $kind, $prefix, $stage ) = @_;
    my $dest = File::Spec->catdir( $stage, 'licenses', 'native', $kind );
    make_path($dest);
    my @files
        = $kind eq 'postgresql'
        ? qw(server_license.txt commandlinetools_3rd_party_licenses.txt)
        : qw(LICENSE README);
    for my $name (@files) {
        _copy_required(
            File::Spec->catfile( $prefix, $name ),
            File::Spec->catfile( $dest,   basename($name) )
        );
    }
    return;
}

sub _copy_required {
    my ( $source, $dest ) = @_;
    croak "Missing native file $source" unless -s $source;
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $!";
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve native work directory $tree"
        unless defined $work_path && defined $tree_path;
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    croak "Refusing to remove path outside native work directory: $tree"
        unless index( lc $tree_path, lc( $work_path . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

1;
