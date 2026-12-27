package PerlMsvc::Build::PrimaNative;

use strict;
use warnings;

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
    my (%arg) = @_;
    for my $key (qw(root out stage source entry target_perl run)) {
        croak "Missing $key for Prima native preparation"
            unless defined $arg{$key};
    }
    croak 'Prima run must be a code reference'
        unless ref $arg{run} eq 'CODE';
    croak 'Prima preparation requires Prima-1.78'
        unless ( $arg{entry}{name} // q{} ) eq 'Prima-1.78';
    for my $key (qw(root out stage source target_perl)) {
        $arg{$key} = File::Spec->rel2abs( $arg{$key} );
    }
    croak "Missing extracted Prima source $arg{source}"
        unless -d $arg{source};
    croak "Missing target Perl $arg{target_perl}"
        unless -s $arg{target_perl};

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
    my (%arg) = @_;
    for my $key (qw(stage prefix)) {
        croak "Missing $key for Prima native bundling"
            unless defined $arg{$key};
    }
    my $source      = File::Spec->catfile( $arg{prefix}, 'lib', 'gif.lib' );
    my $destination = File::Spec->catfile( $arg{stage}, 'site', 'lib',
        'auto', 'Prima', 'gif.lib' );
    croak "Missing installed Prima XS module"
        unless -s File::Spec->catfile( $arg{stage}, 'site', 'lib',
        'auto', 'Prima', 'Prima.dll' );
    _copy_required( $source, $destination );
    return $destination;
}

sub _read_lock_entries {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) };
    croak "Invalid native lock $path: $@" if $@;
    croak "Native lock $path has no libraries"
        unless ref $lock->{libraries} eq 'ARRAY';
    my %found;

    for my $entry ( @{ $lock->{libraries} } ) {
        next unless ref $entry eq 'HASH';
        my $id = $entry->{id} // q{};
        next unless exists $PIN{$id};
        croak "Duplicate $id in $path" if exists $found{$id};
        croak "Invalid $id architecture in $path"
            unless ( $entry->{architecture} // q{} ) eq 'x64';
        for my $field (qw(archive url sha256)) {
            croak "Unexpected $id $field in $path"
                unless ( $entry->{$field} // q{} ) eq $PIN{$id}{$field};
        }
        $found{$id} = $entry;
    }
    for my $id ( keys %PIN ) {
        croak "Missing $id in $path" unless exists $found{$id};
    }
    return \%found;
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
    my $script
        = "\$ErrorActionPreference = 'Stop'; \$ProgressPreference = 'SilentlyContinue'; "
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
        rename $temp, $archive or croak "Cannot cache $archive: $!";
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

sub _extract_gdiplus {
    my ( $archive, $include ) = @_;
    my $directory = File::Spec->catdir( $include, 'gdiplus' );
    make_path($directory);
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my $count = 0;
    for ( ;; ) {
        my $name = $reader->getHeaderInfo->{Name};
        croak "Unsafe GDI+ header entry $name"
            unless $name eq 'gdiplus/'
            || $name =~ m{\Agdiplus/[A-Za-z0-9_-]+\.h\z}x;
        if ( $name ne 'gdiplus/' ) {
            my ($leaf) = $name =~ m{\Agdiplus/([^/]+)\z}x;
            my $path = File::Spec->catfile( $directory, $leaf );
            open my $out, '>:raw', $path
                or croak "Cannot create $path: $!";
            my $data;
            while (1) {
                my $size = $reader->read($data);
                croak "Cannot read $archive: $UnzipError" if $size < 0;
                last                                      if $size == 0;
                print {$out} $data or croak "Cannot write $path: $!";
            }
            close $out or croak "Cannot close $path: $!";
            $count++;
        }
        last unless $reader->nextStream();
    }
    croak "Expected 26 Prima GDI+ headers, found $count" unless $count == 26;
    croak "Missing GDI+ main header in $directory"
        unless -s File::Spec->catfile( $directory, 'gdiplus.h' );
    return;
}

sub _extract_giflib {
    my ( $archive, $prefix ) = @_;
    my $root = 'giflib-6.1.3';
    my $tar  = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read giflib archive $archive";
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        croak "Unsafe entry $name in $archive"
            if $name =~ m{\A[/\\]}x
            || $name =~ m{[\\]}x
            || $name =~ m{\A[A-Za-z]:}x
            || $name =~ m{(?:\A|/)\.\.(?:/|\z)}x;
        croak "Unexpected giflib entry $name"
            unless $name eq $root || index( $name, "$root/" ) == 0;
        croak "Unsafe link $name in $archive"
            if $item->is_symlink || $item->is_hardlink;
    }
    my $before = getcwd();
    chdir $prefix or croak "Cannot enter $prefix: $!";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $@;
    chdir $before or croak "Cannot return to $before: $!";
    croak $error unless $okay;
    my $source = File::Spec->catdir( $prefix, $root );
    croak "Missing giflib source $source" unless -d $source;

    for my $name ( @GIF_SOURCES, 'gif_lib.h', 'COPYING' ) {
        croak "Missing giflib source file $name"
            unless -s File::Spec->catfile( $source, $name );
    }
    return $source;
}

sub _build_giflib {
    my ( $source, $library, $run ) = @_;
    $run->(
        $source, 'cl', '/nologo', '/c', '/MD', '/O2', '/W3',
        '/D_CRT_SECURE_NO_WARNINGS', @GIF_SOURCES
    );
    my @objects = map {s/\.c\z/.obj/rx} @GIF_SOURCES;
    $run->( $source, 'lib', '/nologo', "/OUT:$library", @objects );
    croak "Missing MSVC giflib static library $library" unless -s $library;
    return;
}

sub _patch_prima_source {
    my ($source) = @_;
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
        'my \$bin = "$bin";',
        q{my \$bin = File::Spec->catdir( File::Spec->catfile( dirname(__FILE__), '..' ), '..', '..', 'bin' );}
    );
    return;
}

sub _stage_notices {
    my ( $stage, $gif_source, $prima_source, $entries, $lock_file ) = @_;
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
            . "All 26 w32api headers declare that they are not copyrighted "
            . "and are offered for use, modification, and distribution "
            . "in the public domain. The notice is preserved in gdiplus.h.\n"
    );
    _copy_required( $lock_file, File::Spec->catfile( $native, 'lock.json' ) );
    return;
}

sub _copy_required {
    my ( $source, $destination ) = @_;
    croak "Missing native source file $source" unless -s $source;
    my ( $volume, $directory ) = File::Spec->splitpath($destination);
    make_path( File::Spec->catpath( $volume, $directory ) );
    chmod 0644, $destination
        or croak "Cannot make $destination writable: $!"
        if -f $destination;
    copy( $source, $destination )
        or croak "Cannot copy $source to $destination: $!";
    return;
}

sub _clean_build_path {
    my ($stage) = @_;
    my $vs = $ENV{VSINSTALLDIR}
        // croak 'Prima MSVC build requires VsDevCmd (VSINSTALLDIR)';
    my $sdk = $ENV{WindowsSdkDir}
        // croak 'Prima MSVC build requires the Windows SDK';
    my $windows   = $ENV{SystemRoot} // 'C:\\Windows';
    my @roots     = ( $vs, $sdk, $windows );
    my @candidate = (
        File::Spec->catdir( $stage, 'bin' ),
        split /;/x, ( $ENV{PATH} // q{} )
    );
    my ( @path, %seen );
    for my $directory (@candidate) {
        $directory =~ s/\A"|"\z//gx;
        next unless -d $directory;
        next
            unless _under_root( $directory,
            File::Spec->catdir( $stage, 'bin' ) )
            || grep { _under_root( $directory, $_ ) } @roots;
        my $key = lc $directory;
        next if $seen{$key}++;
        push @path, $directory;
    }
    for my $name (qw(cl.exe link.exe nmake.exe lib.exe)) {
        croak "Missing $name on clean Prima MSVC PATH"
            unless grep { -f File::Spec->catfile( $_, $name ) } @path;
    }
    croak 'Missing target Perl on clean Prima MSVC PATH'
        unless -s File::Spec->catfile( $path[0], 'perl.exe' );
    return join ';', @path;
}

sub _under_root {
    my ( $path, $root ) = @_;
    $path =~ tr{\\}{/};
    $root =~ tr{\\}{/};
    $path =~ s{/+\z}{}x;
    $root =~ s{/+\z}{}x;
    return lc($path) eq lc($root)
        || index( lc($path), lc( $root . '/' ) ) == 0;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve Prima work directory $tree"
        unless defined $work_path && defined $tree_path;
    croak "Refusing to remove Prima native work root $tree"
        if lc($tree_path) eq lc($work_path);
    croak "Refusing to remove path outside Prima native work: $tree"
        unless _under_root( $tree_path, $work_path );
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

1;
