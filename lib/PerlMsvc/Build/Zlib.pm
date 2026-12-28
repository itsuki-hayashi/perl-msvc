package PerlMsvc::Build::Zlib;

use strict;
use warnings;
use English qw(-no_match_vars);
sub SHA256_BITS () { return 256; }
sub DOLLAR_SIGN () { return q{$}; }
our $VERSION = '0.1.0';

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
    my (%arg) = @ARG;
    for my $key (qw(root out stage run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for zlib preparation";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }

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
        my $path = File::Spec->catfile( $src_root, split m{/}xms, $file );
        if ( !( -s $path ) ) {
            croak "Missing zlib source file $path";
        }
    }

    $arg{run}->(
        $src_root, 'nmake', '/nologo', '/f', 'win32/Makefile.msc', 'zlib.lib'
    );
    my $static = File::Spec->catfile( $src_root, 'zlib.lib' );
    if ( !( -s $static ) ) {
        croak "zlib static library was not built: $static";
    }

    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    make_path( $include, $lib );
    for my $header (qw(zlib.h zconf.h)) {
        copy(
            File::Spec->catfile( $src_root, $header ),
            File::Spec->catfile( $include,  $header )
        ) or croak "Cannot stage zlib header $header: $OS_ERROR";
    }
    copy( $static, File::Spec->catfile( $lib, 'zlib.lib' ) )
        or croak "Cannot stage zlib static library: $OS_ERROR";

    my $license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'zlib' );
    make_path($license_dir);
    copy(
        File::Spec->catfile( $src_root,    'LICENSE' ),
        File::Spec->catfile( $license_dir, 'LICENSE' )
    ) or croak "Cannot stage zlib license: $OS_ERROR";
    my $native_license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native' );
    copy( $lock_file,
        File::Spec->catfile( $native_license_dir, 'lock.json' ) )
        or croak "Cannot stage native lock in $native_license_dir: $OS_ERROR";

    return $prefix;
}

sub build_options {
    my (%arg)   = @ARG;
    my $prefix  = $arg{prefix} // croak 'Missing zlib prefix';
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    for my $file (qw(include/zlib.h include/zconf.h lib/zlib.lib)) {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $file );
        if ( !( -s $path ) ) {
            croak "Missing zlib build file $path";
        }
    }
    return {
        env => {
            PERL_MSVC_ZLIB_PREFIX => $prefix,
            INCLUDE => $include . q{;} . ( $ENV{INCLUDE} // q{} ),
            LIB     => $lib . q{;} .     ( $ENV{LIB}     // q{} ),
        },
        makefile_args => [],
    };
}

sub prepare_nytprof_source {
    my (%arg)    = @ARG;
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
    my (%arg) = @ARG;
    for my $key (qw(stage source version)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for NYTProf zlib verification";
        }
    }
    my $makefile = File::Spec->catfile( $arg{source}, 'Makefile' );
    open my $fh, '<:raw', $makefile
        or croak "Cannot read NYTProf Makefile $makefile: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close NYTProf Makefile $makefile: $OS_ERROR";
    if ( !( $body =~ /^DEFINE\s*=.*-DHAS_ZLIB\b/xms ) ) {
        croak 'NYTProf Makefile did not enable HAS_ZLIB';
    }
    if ( !( $body =~ /^EXTRALIBS\s*=.*zlib[.]lib/ixms ) ) {
        croak 'NYTProf Makefile did not link static zlib.lib';
    }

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
        q{my }
            . DOLLAR_SIGN
            . q{sum = 0; }
            . DOLLAR_SIGN
            . q{sum += }
            . DOLLAR_SIGN
            . q{_ for 1 .. 5000; }
            . q<die q{bad sum} unless >
            . DOLLAR_SIGN
            . q{sum == 12502500;}
    );
    write_file(
        File::Spec->catfile( $scratch, 'reader.pl' ),
        'require Devel::NYTProf::Data; ' . q{my }
            . DOLLAR_SIGN
            . q{p = Devel::NYTProf::Data->new(}
            . '{filename => q{nytprof.out}, quiet => 1}); '
            . q{print ref(}
            . DOLLAR_SIGN . q{p);}
    );
    my $before = getcwd();
    my $okay   = eval {
        chdir $scratch or croak "Cannot enter $scratch: $OS_ERROR";
        my $result;
        {
            local $ENV{NYTPROF} = 'start=no';
            $result = capture( $perl, 'constants.pl' );
        }
        if ( !( $result eq "$arg{version} 6" ) ) {
            croak
                "NYTProf zlib probe returned '$result', expected '$arg{version} 6'";
        }
        {
            local $ENV{NYTPROF} = 'file=nytprof.out:compress=6';
            capture( $perl, '-d:NYTProf', 'profile.pl' );
        }
        my $profile_file = File::Spec->catfile( $scratch, 'nytprof.out' );
        if ( !( -s $profile_file ) ) {
            croak "NYTProf did not write a compressed profile: $profile_file";
        }
        open my $profile_fh, '<:raw', $profile_file
            or croak "Cannot read $profile_file: $OS_ERROR";
        local $INPUT_RECORD_SEPARATOR = undef;
        my $profile = <$profile_fh>;
        close $profile_fh or croak "Cannot close $profile_file: $OS_ERROR";
        my $signature = 'Compressed at level 6 with zlib ' . $arg{version};
        if ( index( $profile, $signature ) < 0 ) {
            croak "NYTProf profile lacks '$signature'";
        }
        {
            local $ENV{NYTPROF} = 'start=no';
            my $reader_result = capture( $perl, 'reader.pl' );
            if ( !( $reader_result eq 'Devel::NYTProf::Data' ) ) {
                croak
                    "NYTProf could not read compressed profile: $reader_result";
            }
        }
        1;
    };
    my $error = $EVAL_ERROR;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( !($okay) ) {
        croak $error;
    }
    return;
}

sub _read_entry {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @entries
        = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq 'zlib' }
        @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock needs exactly one zlib entry';
    }
    my $entry = $entries[0];

    for my $key (
        qw(id version archive architecture provider sha256 url fallback_url))
    {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key in zlib lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak 'Wrong zlib architecture';
    }
    if ( !( $entry->{version} =~ /\A\d+[.]\d+(?:[.]\d+)?\z/xms ) ) {
        croak 'Invalid zlib version';
    }
    if ( !( $entry->{archive} eq 'zlib-' . $entry->{version} . '.zip' ) ) {
        croak 'Unsafe zlib archive name';
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid zlib SHA-256';
    }
    my $number = $entry->{version};
    $number =~ s/[.]//gxms;
    if (!(  $entry->{url} eq
            "https://github.com/madler/zlib/releases/download/v$entry->{version}/zlib$number.zip"
        )
        )
    {
        croak 'Invalid zlib release URL';
    }
    if ( !( $entry->{fallback_url} eq "https://zlib.net/zlib$number.zip" ) ) {
        croak 'Invalid zlib fallback URL';
    }
    return $entry;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @ARG;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        my $valid = eval { _check_hash( $archive, $entry->{sha256} ); 1 };
        if ($valid) {
            return $archive;
        }
        unlink $archive or croak "Cannot remove invalid $archive: $OS_ERROR";
    }
    my $temp = "$archive.$PID";
    my @errors;
    for my $url ( $entry->{url}, $entry->{fallback_url} ) {
        if ( -f $temp ) {
            unlink $temp or croak "Cannot remove $temp: $OS_ERROR";
        }
        my $script
            = q{$}
            . q{ErrorActionPreference = 'Stop'; } . q{$}
            . q{ProgressPreference = 'SilentlyContinue'; }
            . 'Invoke-WebRequest -UseBasicParsing -Uri '
            . _ps_quote($url)
            . ' -OutFile '
            . _ps_quote($temp);
        my $encoded = encode_base64( encode( 'UTF-16LE', $script ), q{} );
        my $valid   = eval {
            $arg->{run}->(
                $arg->{root},      'powershell.exe',  '-NoProfile',
                '-NonInteractive', '-EncodedCommand', $encoded
            );
            _check_hash( $temp, $entry->{sha256} );
            rename $temp, $archive
                or croak "Cannot cache $archive: $OS_ERROR";
            1;
        };
        if ($valid) {
            return $archive;
        }
        push @errors, "$url: $EVAL_ERROR";
    }
    if ( -f $temp ) {
        unlink $temp or croak "Cannot remove $temp: $OS_ERROR";
    }
    croak "Cannot download verified zlib source:\n" . join "\n", @errors;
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

sub _ps_quote {
    my ($value) = @ARG;
    $value =~ s/'/''/gxms;
    return "'$value'";
}

sub _extract_source {
    my ( $archive, $target, $version ) = @ARG;
    my $root   = "zlib-$version";
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my %seen;
    while (1) {
        my $name = $reader->getHeaderInfo->{Name};
        if ( $name
            =~ m{(?:\A[/\\]|\A[[:alpha:]]:|\\|(?:\A|/)[.][.](?:/|\z))}xms )
        {
            croak "Unsafe zlib ZIP entry $name";
        }
        if ( !( index( $name, "$root/" ) == 0 ) ) {
            croak "Unexpected zlib ZIP root in $name";
        }
        if ( $name !~ m{/\z}xms ) {
            if ( $seen{$name}++ ) {
                croak "Duplicate zlib ZIP entry $name";
            }
            my $path = File::Spec->catfile( $target, split m{/}xms, $name );
            make_path( dirname($path) );
            my $content = q{};
            while (1) {
                my $data;
                my $size = $reader->read($data);
                if ( $size < 0 ) {
                    croak "ZIP read error in $archive: $UnzipError";
                }
                if ( $size == 0 ) { last; }
                $content .= $data;
            }
            open my $fh, '>:raw', $path
                or croak "Cannot create $path: $OS_ERROR";
            print {$fh} $content or croak "Cannot write $path: $OS_ERROR";
            close $fh            or croak "Cannot close $path: $OS_ERROR";
        }
        if ( !( $reader->nextStream() ) ) { last; }
    }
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
        croak "Cannot resolve zlib work directory $tree";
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
