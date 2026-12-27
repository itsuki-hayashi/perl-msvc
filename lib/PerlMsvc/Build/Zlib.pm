package PerlMsvc::Build::Zlib;

use strict;
use warnings;

use Carp                  qw(croak);
use Cwd                   qw(abs_path getcwd);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use File::Temp            qw(tempdir);
use IO::Uncompress::Unzip qw($UnzipError);
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(capture replace_once write_file);

our @EXPORT_OK = qw(
    prepare_zlib build_options prepare_nytprof_source verify_nytprof
);

sub prepare_zlib {
    my (%arg) = @_;
    for my $key (qw(root out stage run)) {
        croak "Missing $key for zlib preparation" unless defined $arg{$key};
    }
    croak 'run must be a code reference' unless ref $arg{run} eq 'CODE';

    my $lock_file = File::Spec->catfile( $arg{root}, 'native-lock.json' );
    my $entry     = _read_entry($lock_file);
    my $cache     = File::Spec->catdir( $arg{out}, 'native-cache' );
    my $work      = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my $prefix    = File::Spec->catdir( $work,     'zlib' );
    make_path( $cache, $work );
    my $archive = _cached_archive( $entry, $cache, \%arg );

    _remove_owned_tree( $prefix, $work );
    my $source = File::Spec->catdir( $prefix, 'source' );
    make_path($source);
    _extract_source( $archive, $source, $entry->{version} );
    my $src_root = File::Spec->catdir( $source, 'zlib-' . $entry->{version} );
    for my $file (qw(zlib.h zconf.h LICENSE win32/Makefile.msc)) {
        my $path = File::Spec->catfile( $src_root, split m{/}x, $file );
        croak "Missing zlib source file $path" unless -s $path;
    }

    $arg{run}->(
        $src_root, 'nmake', '/nologo', '/f', 'win32/Makefile.msc', 'zlib.lib'
    );
    my $static = File::Spec->catfile( $src_root, 'zlib.lib' );
    croak "zlib static library was not built: $static" unless -s $static;

    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    make_path( $include, $lib );
    for my $header (qw(zlib.h zconf.h)) {
        copy(
            File::Spec->catfile( $src_root, $header ),
            File::Spec->catfile( $include,  $header )
        ) or croak "Cannot stage zlib header $header: $!";
    }
    copy( $static, File::Spec->catfile( $lib, 'zlib.lib' ) )
        or croak "Cannot stage zlib static library: $!";

    my $license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'zlib' );
    make_path($license_dir);
    copy(
        File::Spec->catfile( $src_root,    'LICENSE' ),
        File::Spec->catfile( $license_dir, 'LICENSE' )
    ) or croak "Cannot stage zlib license: $!";
    my $native_license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native' );
    copy( $lock_file,
        File::Spec->catfile( $native_license_dir, 'lock.json' ) )
        or croak "Cannot stage native lock in $native_license_dir: $!";

    return $prefix;
}

sub build_options {
    my (%arg)   = @_;
    my $prefix  = $arg{prefix} // croak 'Missing zlib prefix';
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    for my $file (qw(include/zlib.h include/zconf.h lib/zlib.lib)) {
        my $path = File::Spec->catfile( $prefix, split m{/}x, $file );
        croak "Missing zlib build file $path" unless -s $path;
    }
    return {
        env => {
            PERL_MSVC_ZLIB_PREFIX => $prefix,
            INCLUDE => $include . ';' . ( $ENV{INCLUDE} // q{} ),
            LIB     => $lib . ';' .     ( $ENV{LIB}     // q{} ),
        },
        makefile_args => [],
    };
}

sub prepare_nytprof_source {
    my (%arg)    = @_;
    my $source   = $arg{source} // croak 'Missing NYTProf source';
    my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );

    # NYTProf splits INCLUDE on ':' on Windows and maps -lz to z.lib.
    # Supply an explicit MSVC static library through this extracted source.
    replace_once(
        $makefile,
        "    if \$opt_zlib;\n",
        "    if \$opt_zlib && !\$ENV{PERL_MSVC_ZLIB_PREFIX};\n"
    );
    replace_once(
        $makefile,
        "WriteMakefile(\n    NAME",
        <<'PERL' . "\nWriteMakefile(\n    NAME"
if (my $zlib_prefix = $ENV{PERL_MSVC_ZLIB_PREFIX}) {
    my $header = File::Spec->catfile($zlib_prefix, 'include', 'zlib.h');
    my $archive = File::Spec->catfile($zlib_prefix, 'lib', 'zlib.lib');
    die "Missing zlib header $header\n" unless -s $header;
    die "Missing zlib static library $archive\n" unless -s $archive;
    $INCLUDE = '-I"' . File::Spec->catdir($zlib_prefix, 'include') . '" ' . ($INCLUDE // '');
    $mm_opts{DEFINE} .= ' -DHAS_ZLIB';
    push @libs, '-lzlib';
}
PERL
    );
    return;
}

sub verify_nytprof {
    my (%arg) = @_;
    for my $key (qw(stage source version)) {
        croak "Missing $key for NYTProf zlib verification"
            unless defined $arg{$key};
    }
    my $makefile = File::Spec->catfile( $arg{source}, 'Makefile' );
    open my $fh, '<:raw', $makefile
        or croak "Cannot read NYTProf Makefile $makefile: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close NYTProf Makefile $makefile: $!";
    croak 'NYTProf Makefile did not enable HAS_ZLIB'
        unless $body =~ /^DEFINE\s*=.*-DHAS_ZLIB\b/mx;
    croak 'NYTProf Makefile did not link static zlib.lib'
        unless $body =~ /^EXTRALIBS\s*=.*zlib\.lib/mix;

    my $perl    = File::Spec->catfile( $arg{stage}, 'bin', 'perl.exe' );
    my $scratch = tempdir(
        'nytprof-zlib-XXXXXX',
        DIR     => $arg{source},
        CLEANUP => 1
    );
    write_file(
        File::Spec->catfile( $scratch, 'constants.pl' ),
        'require Devel::NYTProf; '
            . 'print Devel::NYTProf::Constants::NYTP_ZLIB_VERSION(), q{ }, '
            . 'Devel::NYTProf::Constants::NYTP_DEFAULT_COMPRESSION();'
    );
    write_file(
        File::Spec->catfile( $scratch, 'profile.pl' ),
        'my $sum = 0; $sum += $_ for 1 .. 5000; '
            . 'die q{bad sum} unless $sum == 12502500;'
    );
    write_file(
        File::Spec->catfile( $scratch, 'reader.pl' ),
        'require Devel::NYTProf::Data; '
            . 'my $p = Devel::NYTProf::Data->new('
            . '{filename => q{nytprof.out}, quiet => 1}); '
            . 'print ref($p);'
    );
    my $before = getcwd();
    my $okay   = eval {
        chdir $scratch or croak "Cannot enter $scratch: $!";
        my $result;
        {
            local $ENV{NYTPROF} = 'start=no';
            $result = capture( $perl, 'constants.pl' );
        }
        croak
            "NYTProf zlib probe returned '$result', expected '$arg{version} 6'"
            unless $result eq "$arg{version} 6";
        {
            local $ENV{NYTPROF} = 'file=nytprof.out:compress=6';
            capture( $perl, '-d:NYTProf', 'profile.pl' );
        }
        my $profile_file = File::Spec->catfile( $scratch, 'nytprof.out' );
        croak "NYTProf did not write a compressed profile: $profile_file"
            unless -s $profile_file;
        open my $profile_fh, '<:raw', $profile_file
            or croak "Cannot read $profile_file: $!";
        local $/ = undef;
        my $profile = <$profile_fh>;
        close $profile_fh or croak "Cannot close $profile_file: $!";
        my $signature = 'Compressed at level 6 with zlib ' . $arg{version};
        croak "NYTProf profile lacks '$signature'"
            if index( $profile, $signature ) < 0;
        {
            local $ENV{NYTPROF} = 'start=no';
            my $reader_result = capture( $perl, 'reader.pl' );
            croak "NYTProf could not read compressed profile: $reader_result"
                unless $reader_result eq 'Devel::NYTProf::Data';
        }
        1;
    };
    my $error = $@;
    chdir $before or croak "Cannot return to $before: $!";
    croak $error unless $okay;
    return;
}

sub _read_entry {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $@";
    croak 'Native lock needs a libraries array'
        unless ref $lock->{libraries} eq 'ARRAY';
    my @entries = grep { ref $_ eq 'HASH' && ( $_->{id} // q{} ) eq 'zlib' }
        @{ $lock->{libraries} };
    croak 'Native lock needs exactly one zlib entry' unless @entries == 1;
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        croak "Missing $key in zlib lock" unless defined $entry->{$key};
    }
    croak 'Wrong zlib architecture' unless $entry->{architecture} eq 'x64';
    croak 'Invalid zlib version'
        unless $entry->{version} =~ /\A\d+\.\d+(?:\.\d+)?\z/x;
    croak 'Unsafe zlib archive name'
        unless $entry->{archive} eq 'zlib-' . $entry->{version} . '.zip';
    croak 'Invalid zlib SHA-256'
        unless $entry->{sha256} =~ /\A[0-9a-f]{64}\z/x;
    my $number = $entry->{version};
    $number =~ s/\.//gx;
    croak 'Invalid zlib release URL'
        unless $entry->{url} eq "https://www.zlib.net/zlib$number.zip";
    return $entry;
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

sub _check_hash {
    my ( $path, $wanted ) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    my $got = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $!";
    croak "SHA-256 mismatch for $path: expected $wanted, got $got"
        unless $got eq $wanted;
    return;
}

sub _ps_quote {
    my ($value) = @_;
    $value =~ s/'/''/gx;
    return "'$value'";
}

sub _extract_source {
    my ( $archive, $target, $version ) = @_;
    my $root   = "zlib-$version";
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my %seen;
    for ( ;; ) {
        my $name = $reader->getHeaderInfo->{Name};
        croak "Unsafe zlib ZIP entry $name"
            if $name =~ m{(?:\A[/\\]|\A[A-Za-z]:|\\|(?:\A|/)\.\.(?:/|\z))}x;
        croak "Unexpected zlib ZIP root in $name"
            unless index( $name, "$root/" ) == 0;
        if ( $name !~ m{/\z}x ) {
            croak "Duplicate zlib ZIP entry $name" if $seen{$name}++;
            my $path = File::Spec->catfile( $target, split m{/}x, $name );
            make_path( dirname($path) );
            my $content = q{};
            while (1) {
                my $data;
                my $size = $reader->read($data);
                croak "ZIP read error in $archive: $UnzipError"
                    if $size < 0;
                last if $size == 0;
                $content .= $data;
            }
            open my $fh, '>:raw', $path
                or croak "Cannot create $path: $!";
            print {$fh} $content or croak "Cannot write $path: $!";
            close $fh            or croak "Cannot close $path: $!";
        }
        last unless $reader->nextStream();
    }
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve zlib work directory $tree"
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
