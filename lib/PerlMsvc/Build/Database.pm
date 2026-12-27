package PerlMsvc::Build::Database;

use strict;
use warnings;
use English qw(-no_match_vars);
sub SHA256_BITS () { return 256; }
our $VERSION = '0.1.0';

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
use PerlMsvc::Build::Util ();

our @EXPORT_OK = qw(prepare_clients dbd_build_options bundle_database_dlls);

my @OPENSSL_DLLS = qw(libcrypto-3-x64.dll libssl-3-x64.dll);
my %CLIENT_FILES = (
    postgresql => [
        qw(bin/libpq.dll bin/libintl-8.dll bin/libiconv-2.dll bin/pg_config.exe lib/libpq.lib server_license.txt commandlinetools_3rd_party_licenses.txt)
    ],
    mysql => [qw(lib/libmysql.dll lib/libmysql.lib LICENSE README)],
);

sub prepare_clients {
    my (%arg) = @ARG;
    for my $key (qw(root out stage openssl_prefix run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for database client preparation";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }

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
        or croak "Cannot copy native lock to $licenses: $OS_ERROR";
    return \%prefixes;
}

sub dbd_build_options {
    my (%arg)  = @ARG;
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
    my (%arg) = @ARG;
    for my $key (qw(kind stage prefix openssl_prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for database DLL bundling";
        }
    }
    my $kind    = $arg{kind};
    my %xs_name = ( postgresql => 'Pg', mysql => 'mysql' );
    if ( !( $xs_name{$kind} ) ) {
        croak "Unsupported database client $kind";
    }
    my @xs_dlls;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                my $name = $xs_name{$kind};
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]DBD[\\/]\Q$name\E[\\/]\Q$name\E[.]dll\z}ixms
                    )
                {
                    push @xs_dlls, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs_dlls == 1 ) ) {
        croak "Expected one DBD::$xs_name{$kind} XS DLL, found "
            . scalar @xs_dlls;
    }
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
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{clients} eq 'ARRAY' ) ) {
        croak 'Native lock needs a clients array';
    }
    my %seen;

    for my $entry ( @{ $lock->{clients} } ) {
        if ( !( ref $entry eq 'HASH' ) ) {
            croak 'Invalid native lock entry';
        }
        for my $key (
            qw(id version archive architecture provider root sha256 url))
        {
            if ( !( defined $entry->{$key} ) ) {
                croak "Missing $key in native lock";
            }
        }
        my $id = $entry->{id};
        if ( !( $id eq 'postgresql' || $id eq 'mysql' ) ) {
            croak "Unsupported native client $id";
        }
        if ( $seen{$id}++ ) {
            croak "Duplicate native client $id";
        }
        if ( !( $entry->{architecture} eq 'x64' ) ) {
            croak "Wrong architecture for $id";
        }
        if (!(  $entry->{archive}
                =~ /\A[[:alnum:]][[:alnum:]_.+-]*[.]zip\z/xms
            )
            )
        {
            croak "Unsafe archive name $entry->{archive}";
        }
        if ( !( $entry->{root} =~ /\A[[:alnum:]][[:alnum:]_.+-]*\z/xms ) ) {
            croak "Unsafe archive root $entry->{root}";
        }
        if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
            croak "Invalid SHA-256 for $id";
        }
        my $host
            = $id eq 'postgresql'
            ? 'get.enterprisedb.com'
            : 'cdn.mysql.com';
        if (!(  $entry->{url}
                =~ m{\Ahttps://\Q$host\E/.*/\Q$entry->{archive}\E\z}xms
            )
            )
        {
            croak "Invalid URL for $id";
        }
    }
    if ( !( $seen{postgresql} && $seen{mysql} ) ) {
        croak 'Native lock must pin PostgreSQL and MySQL';
    }
    return $lock;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @ARG;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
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
            $arg->{root},      'powershell.exe',  '-NoProfile',
            '-NonInteractive', '-EncodedCommand', $encoded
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
    my ( $path, $wanted ) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    my $got = Digest::SHA->new(SHA256_BITS)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    if ( !( $got eq $wanted ) ) {
        croak "SHA-256 mismatch for $path: expected $wanted, got $got";
    }
    return;
}

sub _extract_client {
    my ( $archive, $entry, $prefix ) = @ARG;
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my %required = map { $ARG => 1 } @{ $CLIENT_FILES{ $entry->{id} } };
    while (1) {
        my $name = $reader->getHeaderInfo->{Name};
        if ( $name
            =~ m{(?:\A[/\\]|\A[[:alpha:]]:|\\|(?:\A|/)[.][.](?:/|\z))}xms )
        {
            croak "Unsafe ZIP entry $name in $archive";
        }
        my $root = $entry->{root};
        if ( $name =~ m{\A\Q$root\E/(.+)\z}xms ) {
            my $relative = $1;
            my $include  = $relative =~ m{\Ainclude/.+[^/]\z}xms;
            if ( $required{$relative} || $include ) {
                my $path
                    = File::Spec->catfile( $prefix, split m{/}xms,
                    $relative );
                make_path( dirname($path) );
                open my $fh, '>:raw', $path
                    or croak "Cannot create $path: $OS_ERROR";
                PerlMsvc::Build::Util::copy_unzip_entry( $reader, $fh,
                    $archive );
                close $fh or croak "Cannot close $path: $OS_ERROR";
                delete $required{$relative};
            }
        }
        if ( !( $reader->nextStream() ) ) { last; }
    }
    if (%required) {
        croak "Missing native archive entries in $archive: " . join q{, },
            sort keys %required;
    }
    return;
}

sub _check_client {
    my ( $kind, $prefix ) = @ARG;
    if ( !( exists $CLIENT_FILES{$kind} ) ) {
        croak "Unsupported database client $kind";
    }
    my @files
        = $kind eq 'postgresql'
        ? qw(bin/libpq.dll lib/libpq.lib include/libpq-fe.h bin/pg_config.exe)
        : qw(lib/libmysql.dll lib/libmysql.lib include/mysql.h);
    for my $name (@files) {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing native client file $path";
        }
    }
    return;
}

sub _write_mysql_config {
    my ($prefix) = @ARG;
    my $bin = File::Spec->catdir( $prefix, 'bin' );
    make_path($bin);
    my $path = File::Spec->catfile( $bin, 'mysql_config.bat' );
    open my $fh, '>:raw', $path or croak "Cannot create $path: $OS_ERROR";
    print {$fh} "\@echo off\r\nif \"%~1\"==\"--version\" echo 8.4.13.1\r\n"
        or croak "Cannot write $path: $OS_ERROR";
    close $fh or croak "Cannot close $path: $OS_ERROR";
    return;
}

sub _stage_license {
    my ( $kind, $prefix, $stage ) = @ARG;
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
    my ( $source, $dest ) = @ARG;
    if ( !( -s $source ) ) {
        croak "Missing native file $source";
    }
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $OS_ERROR";
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    if ( !( defined $work_path && defined $tree_path ) ) {
        croak "Cannot resolve native work directory $tree";
    }
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $work_path . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside native work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

1;
