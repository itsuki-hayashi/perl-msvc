package PerlMsvc::Build::PrimaNative;

use strict;
use warnings;
use English qw(-no_match_vars);
sub PRIMA_HEADER_COUNT () { return 26; }
sub SHA256_BITS ()        { return 256; }
sub WRITABLE_FILE_MODE () { return oct '644'; }
sub DOLLAR_SIGN ()        { return q{$}; }
sub BACKSLASH ()          { return q{\\}; }
our $VERSION = '0.1.0';

use Archive::Tar          ();
use Carp                  qw(croak);
use Cwd                   qw(abs_path getcwd);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Copy            qw(copy);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use IO::Uncompress::Unzip qw($UnzipError);
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(replace_once write_file);
use List::Util            qw(any);

our @EXPORT_OK = qw(prepare_for_entry bundle_for_entry);

my %PIN = (
    'prima-gdiplus-headers' => {
        archive => 'gdiplus.zip',
        url     => 'http://prima.eu.org/download/gdiplus.zip',
        sha256  =>
            'eb8f7d4e345807300f0da32f5a9c8cc68c3545e1d8e1458a8cf81149b37edfbb',
    },
    giflib => {
        archive => 'giflib_6.1.3.orig.tar.gz',
        url     =>
            'https://deb.debian.org/debian/pool/main/g/giflib/giflib_6.1.3.orig.tar.gz',
        sha256 =>
            'b65b66b99f0424b93525f987386f22fc5efb9da2bfc92ad4a532249aaffbab0e',
    },
);

my @GIF_SOURCES = qw(
    dgif_lib.c egif_lib.c gifalloc.c gif_err.c gif_font.c gif_hash.c
    openbsd-reallocarray.c quantize.c
);

sub prepare_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(root out stage source entry target_perl run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for Prima native preparation";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'Prima run must be a code reference';
    }
    if ( !( ( $arg{entry}{name} // q{} ) eq 'Prima-1.78' ) ) {
        croak 'Prima preparation requires Prima-1.78';
    }
    for my $key (qw(root out stage source target_perl)) {
        $arg{$key} = File::Spec->rel2abs( $arg{$key} );
    }
    if ( !( -d $arg{source} ) ) {
        croak "Missing extracted Prima source $arg{source}";
    }
    if ( !( -s $arg{target_perl} ) ) {
        croak "Missing target Perl $arg{target_perl}";
    }

    my $lock_file = File::Spec->catfile( $arg{root}, 'native-lock.json' );
    my $entries   = _read_lock_entries($lock_file);
    my $cache     = File::Spec->catdir( $arg{out}, 'native-cache' );
    my $work      = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my $prefix    = File::Spec->catdir( $work,     'prima-gui' );
    make_path( $cache, $work );
    my $headers_archive
        = _cached_archive( $entries->{'prima-gdiplus-headers'}, $cache,
        \%arg );
    my $gif_archive = _cached_archive( $entries->{giflib}, $cache, \%arg );
    _remove_owned_tree( $prefix, $work );
    make_path($prefix);

    _extract_gdiplus( $headers_archive,
        File::Spec->catdir( $arg{source}, 'include' ) );
    my $gif_source = _extract_giflib( $gif_archive, $prefix );
    my $path       = _clean_build_path( $arg{stage} );
    my $gif_lib    = File::Spec->catfile( $prefix, 'lib', 'gif.lib' );
    make_path( File::Spec->catdir( $prefix, 'lib' ) );
    {
        local $ENV{PATH} = $path;
        _build_giflib( $gif_source, $gif_lib, $arg{run} );
    }
    _copy_required(
        File::Spec->catfile( $gif_source,  'gif_lib.h' ),
        File::Spec->catfile( $arg{source}, 'include', 'gif_lib.h' )
    );
    _copy_required( $gif_lib,
        File::Spec->catfile( $arg{source}, 'gif.lib' ) );
    _patch_prima_source( $arg{source} );
    _stage_notices( $arg{stage}, $gif_source, $arg{source},
        $entries, $lock_file );

    return {
        prefix => $prefix,
        env    => {
            PATH               => $path,
            PRIMA_WITH_FRIBIDI => 0,
            PRIMA_WITH_LIBTHAI => 0,
            PRIMA_WITH_OPENMP  => 0,
        },
        unset_env => [
            qw(
                PKG_CONFIG PKG_CONFIG_PATH PKG_CONFIG_LIBDIR
                PERL5LIB PERLLIB PERL5OPT PERL_LOCAL_LIB_ROOT PERL_MM_OPT PERL_MB_OPT
                PRIMA_INC PRIMA_LIBS PRIMA_LD PRIMA_LDDLFLAGS
                PRIMA_EXTRA_CCFLAGS PRIMA_EXTRA_LDFLAGS
                CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
            )
        ],
        makefile_args => [],
    };
}

sub bundle_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(stage prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for Prima native bundling";
        }
    }
    my $source      = File::Spec->catfile( $arg{prefix}, 'lib', 'gif.lib' );
    my $destination = File::Spec->catfile( $arg{stage}, 'site', 'lib',
        'auto', 'Prima', 'gif.lib' );
    if (!(  -s File::Spec->catfile(
                $arg{stage}, 'site', 'lib', 'auto', 'Prima', 'Prima.dll'
            )
        )
        )
    {
        croak 'Missing installed Prima XS module';
    }
    _copy_required( $source, $destination );
    return $destination;
}

sub _read_lock_entries {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) };
    if ($EVAL_ERROR) {
        croak "Invalid native lock $path: $EVAL_ERROR";
    }
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak "Native lock $path has no libraries";
    }
    my %found;

    for my $entry ( @{ $lock->{libraries} } ) {
        if ( !( ref $entry eq 'HASH' ) ) { next; }
        my $id = $entry->{id} // q{};
        if ( !( exists $PIN{$id} ) ) { next; }
        if ( exists $found{$id} ) {
            croak "Duplicate $id in $path";
        }
        if ( !( ( $entry->{architecture} // q{} ) eq 'x64' ) ) {
            croak "Invalid $id architecture in $path";
        }
        for my $field (qw(archive url sha256)) {
            if ( !( ( $entry->{$field} // q{} ) eq $PIN{$id}{$field} ) ) {
                croak "Unexpected $id $field in $path";
            }
        }
        $found{$id} = $entry;
    }
    for my $id ( keys %PIN ) {
        if ( !( exists $found{$id} ) ) {
            croak "Missing $id in $path";
        }
    }
    return \%found;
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
    my $script
        = q{$}
        . q{ErrorActionPreference = 'Stop'; } . q{$}
        . q{ProgressPreference = 'SilentlyContinue'; }
        . 'Invoke-WebRequest -UseBasicParsing -Uri '
        . _ps_quote( $entry->{url} )
        . ' -OutFile '
        . _ps_quote($temp);
    my $encoded = encode_base64( encode( 'UTF-16LE', $script ), q{} );
    eval {
        $arg->{run}->(
            $arg->{root}, 'powershell.exe', '-NoProfile', '-NonInteractive',
            '-EncodedCommand', $encoded
        );
        _check_hash( $temp, $entry->{sha256} );
        rename $temp, $archive or croak "Cannot cache $archive: $OS_ERROR";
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

sub _extract_gdiplus {
    my ( $archive, $include ) = @ARG;
    my $directory = File::Spec->catdir( $include, 'gdiplus' );
    make_path($directory);
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my $count = 0;
    while (1) {
        my $name = $reader->getHeaderInfo->{Name};
        if (!(     $name eq 'gdiplus/'
                || $name =~ m{\Agdiplus/[[:alnum:]_-]+[.]h\z}xms
            )
            )
        {
            croak "Unsafe GDI+ header entry $name";
        }
        if ( $name ne 'gdiplus/' ) {
            my ($leaf) = $name =~ m{\Agdiplus/([^/]+)\z}xms;
            my $path = File::Spec->catfile( $directory, $leaf );
            open my $out, '>:raw', $path
                or croak "Cannot create $path: $OS_ERROR";
            PerlMsvc::Build::Util::copy_unzip_entry( $reader, $out,
                $archive );
            close $out or croak "Cannot close $path: $OS_ERROR";
            $count++;
        }
        if ( !( $reader->nextStream() ) ) { last; }
    }
    if ( !( $count == PRIMA_HEADER_COUNT ) ) {
        croak "Expected 26 Prima GDI+ headers, found $count";
    }
    if ( !( -s File::Spec->catfile( $directory, 'gdiplus.h' ) ) ) {
        croak "Missing GDI+ main header in $directory";
    }
    return;
}

sub _extract_giflib {
    my ( $archive, $prefix ) = @ARG;
    my $root = 'giflib-6.1.3';
    my $tar  = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read giflib archive $archive";
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        if (   $name =~ m{\A[/\\]}xms
            || $name =~ m{[\\]}xms
            || $name =~ m{\A[[:alpha:]]:}xms
            || $name =~ m{(?:\A|/)[.][.](?:/|\z)}xms )
        {
            croak "Unsafe entry $name in $archive";
        }
        if ( !( $name eq $root || index( $name, "$root/" ) == 0 ) ) {
            croak "Unexpected giflib entry $name";
        }
        if ( $item->is_symlink || $item->is_hardlink ) {
            croak "Unsafe link $name in $archive";
        }
    }
    my $before = getcwd();
    chdir $prefix or croak "Cannot enter $prefix: $OS_ERROR";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $EVAL_ERROR;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( !($okay) ) {
        croak $error;
    }
    my $source = File::Spec->catdir( $prefix, $root );
    if ( !( -d $source ) ) {
        croak "Missing giflib source $source";
    }

    for my $name ( @GIF_SOURCES, 'gif_lib.h', 'COPYING' ) {
        if ( !( -s File::Spec->catfile( $source, $name ) ) ) {
            croak "Missing giflib source file $name";
        }
    }
    return $source;
}

sub _build_giflib {
    my ( $source, $library, $run ) = @ARG;
    $run->(
        $source, 'cl', '/nologo', '/c', '/MD', '/O2', '/W3',
        '/D_CRT_SECURE_NO_WARNINGS', @GIF_SOURCES
    );
    my @objects = map {s/[.]c\z/.obj/rxms} @GIF_SOURCES;
    $run->( $source, 'lib', '/nologo', "/OUT:$library", @objects );
    if ( !( -s $library ) ) {
        croak "Missing MSVC giflib static library $library";
    }
    return;
}

sub _patch_prima_source {
    my ($source) = @ARG;
    my $options = File::Spec->catfile( $source, 'api', 'options.c' );
    replace_once( $options, <<'OPTIONS_OLD', <<'OPTIONS_NEW' );
#ifdef WITH_LIBTHAI
		"no-libthai", "do not use libthai",
#endif
	};
	*argv = common_argv;
	*argc = sizeof( common_argv) / sizeof( char*);
OPTIONS_OLD
#ifdef WITH_LIBTHAI
		"no-libthai", "do not use libthai",
#endif
		NULL
	};
	*argv = common_argv;
	*argc = sizeof( common_argv) / sizeof( char*) - 1;
OPTIONS_NEW
    my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
    replace_once(
        $makefile,
        q{my }
            . BACKSLASH
            . DOLLAR_SIGN
            . q{bin = "}
            . DOLLAR_SIGN
            . q{bin";},
        q{my }
            . BACKSLASH
            . DOLLAR_SIGN
            . q{bin = File::Spec->catdir( File::Spec->catfile( dirname(__FILE__), '..' ), '..', '..', 'bin' );}
    );
    return;
}

sub _stage_notices {
    my ( $stage, $gif_source, $prima_source, $entries, $lock_file ) = @ARG;
    my $native = File::Spec->catdir( $stage, 'licenses', 'native' );
    my $gifdir = File::Spec->catdir( $native, 'giflib' );
    my $gdid   = File::Spec->catdir( $native, 'prima-gdiplus-headers' );
    make_path( $gifdir, $gdid );
    _copy_required(
        File::Spec->catfile( $gif_source, 'COPYING' ),
        File::Spec->catfile( $gifdir,     'COPYING' )
    );
    _copy_required(
        File::Spec->catfile(
            $prima_source, 'include', 'gdiplus', 'gdiplus.h'
        ),
        File::Spec->catfile( $gdid, 'gdiplus.h' )
    );
    my $header = $entries->{'prima-gdiplus-headers'};
    write_file(
        File::Spec->catfile( $gdid, 'NOTICE.txt' ),
        "Prima C-compatible GDI+ headers\n"
            . "Source: $header->{url}\n"
            . "SHA-256: $header->{sha256}\n"
            . 'All 26 w32api headers declare that they are not copyrighted '
            . 'and are offered for use, modification, and distribution '
            . "in the public domain. The notice is preserved in gdiplus.h.\n"
    );
    _copy_required( $lock_file, File::Spec->catfile( $native, 'lock.json' ) );
    return;
}

sub _copy_required {
    my ( $source, $destination ) = @ARG;
    if ( !( -s $source ) ) {
        croak "Missing native source file $source";
    }
    my ( $volume, $directory ) = File::Spec->splitpath($destination);
    make_path( File::Spec->catpath( $volume, $directory ) );
    if ( -f $destination ) {
        chmod WRITABLE_FILE_MODE, $destination
            or croak "Cannot make $destination writable: $OS_ERROR";
    }
    copy( $source, $destination )
        or croak "Cannot copy $source to $destination: $OS_ERROR";
    return;
}

sub _clean_build_path {
    my ($stage) = @ARG;
    my $vs = $ENV{VSINSTALLDIR}
        // croak 'Prima MSVC build requires VsDevCmd (VSINSTALLDIR)';
    my $sdk = $ENV{WindowsSdkDir}
        // croak 'Prima MSVC build requires the Windows SDK';
    my $windows   = $ENV{SystemRoot} // 'C:\\Windows';
    my @roots     = ( $vs, $sdk, $windows );
    my @candidate = (
        File::Spec->catdir( $stage, 'bin' ),
        split /;/xms, ( $ENV{PATH} // q{} ),
    );
    my ( @path, %seen );
    for my $directory (@candidate) {
        $directory =~ s/\A"|"\z//gxms;
        if ( !( -d $directory ) ) { next; }
        if (!(  _under_root(
                    $directory, File::Spec->catdir( $stage, 'bin' )
                )
                || any { _under_root( $directory, $ARG ) } @roots
            )
            )
        {
            next;
        }
        my $key = lc $directory;
        if ( $seen{$key}++ ) { next; }
        push @path, $directory;
    }
    for my $name (qw(cl.exe link.exe nmake.exe lib.exe)) {
        if ( !( any { -f File::Spec->catfile( $ARG, $name ) } @path ) ) {
            croak "Missing $name on clean Prima MSVC PATH";
        }
    }
    if ( !( -s File::Spec->catfile( $path[0], 'perl.exe' ) ) ) {
        croak 'Missing target Perl on clean Prima MSVC PATH';
    }
    return join q{;}, @path;
}

sub _under_root {
    my ( $path, $root ) = @ARG;
    $path =~ tr{\\}{/};
    $root =~ tr{\\}{/};
    $path =~ s{/+\z}{}xms;
    $root =~ s{/+\z}{}xms;
    return lc($path) eq lc($root)
        || index( lc($path), lc( $root . q{/} ) ) == 0;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    if ( !( defined $work_path && defined $tree_path ) ) {
        croak "Cannot resolve Prima work directory $tree";
    }
    if ( lc($tree_path) eq lc $work_path ) {
        croak "Refusing to remove Prima native work root $tree";
    }
    if ( !( _under_root( $tree_path, $work_path ) ) ) {
        croak "Refusing to remove path outside Prima native work: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

1;
