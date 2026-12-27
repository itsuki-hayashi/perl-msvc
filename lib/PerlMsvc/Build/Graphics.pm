package PerlMsvc::Build::Graphics;

use strict;
use warnings;
use English qw(-no_match_vars);
sub SHA256_BITS ()        { return 256; }
sub WRITABLE_FILE_MODE () { return oct '644'; }
sub DOLLAR_SIGN ()        { return q{$}; }
our $VERSION = '0.1.0';

use Archive::Tar          ();
use Carp                  qw(croak);
use Cwd                   qw(abs_path getcwd);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Find            qw(find);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(replace_once);

our @EXPORT_OK
    = qw(prepare_for_entry prepare_generated_makefile bundle_for_entry);

sub prepare_generated_makefile {
    my (%arg)    = @ARG;
    my $source   = $arg{source} // croak 'Missing GD source directory';
    my $makefile = File::Spec->catfile( $source, 'Makefile' );
    if ( !( -s $makefile ) ) {
        croak "Missing generated GD Makefile $makefile";
    }

    # NMAKE invokes Perl with unquoted slash paths for PL_FILES on Windows.
    replace_once(
        $makefile,
        DOLLAR_SIGN . q{(PERLRUN) lib/GD/Image_pm.PL lib/GD/Image.pm},
        DOLLAR_SIGN . q{(PERLRUN) "lib/GD/Image_pm.PL" "lib/GD/Image.pm"}
    );
    replace_once(
        $makefile,
        DOLLAR_SIGN
            . q{(PERLRUNINST) bdf_scripts/bdf2gdfont_pl.PL bdf_scripts/bdf2gdfont.pl},
        DOLLAR_SIGN
            . q{(PERLRUNINST) "bdf_scripts/bdf2gdfont_pl.PL" "bdf_scripts/bdf2gdfont.pl"}
    );
    return;
}

sub prepare_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(root out stage entry run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for libgd preparation";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }
    if ( !( $arg{entry}{name} =~ /\AGD-/xms ) ) {
        croak 'libgd preparation requires GD';
    }
    if ( !( ( $arg{entry}{native} // q{} ) eq 'libgd' ) ) {
        croak 'libgd preparation requires native kind libgd';
    }
    $arg{root}  = File::Spec->rel2abs( $arg{root} );
    $arg{out}   = File::Spec->rel2abs( $arg{out} );
    $arg{stage} = File::Spec->rel2abs( $arg{stage} );

    my $lock_file = File::Spec->catfile( $arg{root}, 'native-lock.json' );
    my $entry     = _read_lock_entry($lock_file);
    my $cache     = File::Spec->catdir( $arg{out}, 'native-cache' );
    my $work      = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my $prefix    = File::Spec->catdir( $work,     'libgd' );
    my $zlib      = File::Spec->catdir( $work,     'zlib' );
    for my $name (qw(include/zlib.h lib/zlib.lib)) {
        my $path = File::Spec->catfile( $zlib, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing libgd zlib prerequisite $path";
        }
    }
    make_path( $cache, $work );
    my $archive = _cached_archive( $entry, $cache, \%arg );
    _remove_owned_tree( $prefix, $work );
    my $source_root = File::Spec->catdir( $prefix, 'source' );
    make_path($source_root);
    my $source  = _extract_source( $archive, $source_root, $entry );
    my $build   = File::Spec->catdir( $prefix, 'build' );
    my $install = File::Spec->catdir( $prefix, 'install' );
    $arg{run}->(
        $arg{root},
        'cmake',
        '-S',
        $source,
        '-B',
        $build,
        '-G',
        'Ninja',
        '-DCMAKE_BUILD_TYPE=Release',
        '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL',
        "-DCMAKE_INSTALL_PREFIX=$install",
        '-DENABLE_GD_FORMATS=ON',
        '-DENABLE_CPP=OFF',
        '-DENABLE_PNG=OFF',
        '-DENABLE_JPEG=OFF',
        '-DBUILD_TEST=OFF',
        '-DBUILD_SHARED_LIBS=ON',
        '-DBUILD_STATIC_LIBS=OFF',
        '-DZLIB_INCLUDE_DIR=' . File::Spec->catdir( $zlib, 'include' ),
        '-DZLIB_LIBRARY=' . File::Spec->catfile( $zlib, 'lib', 'zlib.lib' ),
    );
    $arg{run}
        ->( $arg{root}, 'cmake', '--build', $build, '--config', 'Release' );
    $arg{run}
        ->( $arg{root}, 'cmake', '--install', $build, '--config', 'Release' );

    _stage_build_outputs( $install, $prefix );
    _stage_license( $source, $arg{stage}, $lock_file );

    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    my $gd_path = $lib;
    $gd_path =~ tr{\\}{/};
    return {
        prefix => $prefix,
        env    => {
            GD_INC  => '-I"' . $include . q{"},
            GD_LIBS => '-L"' . $lib . '" -lgd',
            PATH    => $bin . q{;} . ( $ENV{PATH} // q{} ),
        },
        unset_env     => [],
        makefile_args => [
            '--ignore_missing_gd',
            "--lib_gd_path=$gd_path",
            '--options=GD2 GD_GIF GD_GIFANIM WBMP WINDOWS_BMP GD_UNCLOSEDPOLY VERSION_33',
        ],
    };
}

sub _stage_build_outputs {
    my ( $install, $prefix ) = @ARG;
    my $installed_include = File::Spec->catdir( $install, 'include' );
    opendir my $headers, $installed_include
        or croak "Cannot list libgd headers $installed_include: $OS_ERROR";
    my @headers = grep {/[.]h\z/ixms} readdir $headers;
    closedir $headers
        or croak "Cannot close libgd headers $installed_include: $OS_ERROR";
    my %headers = map { $ARG => 1 } @headers;
    if ( !( $headers{'gd.h'} && $headers{'gd_io.h'} ) ) {
        croak 'Missing installed gd.h and gd_io.h';
    }
    my $include = File::Spec->catdir( $prefix, 'include' );
    make_path($include);

    for my $name (@headers) {
        my $from = File::Spec->catfile( $installed_include, $name );
        my $to   = File::Spec->catfile( $include,           $name );
        copy( $from, $to )
            or croak "Cannot stage libgd header $to: $OS_ERROR";
    }
    for my $name (qw(lib/libgd.lib bin/libgd.dll)) {
        my $from = File::Spec->catfile( $install, split m{/}xms, $name );
        my $to   = File::Spec->catfile( $prefix,  split m{/}xms, $name );
        if ( !( -s $from ) ) {
            croak "Missing libgd build output $from";
        }
        make_path( dirname($to) );
        copy( $from, $to ) or croak "Cannot stage libgd file $to: $OS_ERROR";
    }
    my $gd_lib = File::Spec->catfile( $prefix, 'lib', 'gd.lib' );
    copy( File::Spec->catfile( $prefix, 'lib', 'libgd.lib' ), $gd_lib )
        or croak "Cannot stage libgd import alias $gd_lib: $OS_ERROR";
    _check_prefix($prefix);
    return;
}

sub _stage_license {
    my ( $source, $stage, $lock_file ) = @ARG;
    my $license_dir
        = File::Spec->catdir( $stage, 'licenses', 'native', 'libgd' );
    make_path($license_dir);
    my $license = File::Spec->catfile( $source, 'COPYING' );
    if ( !( -s $license ) ) {
        croak "Missing libgd license $license";
    }
    _copy_staged( $license, File::Spec->catfile( $license_dir, 'COPYING' ) );
    my $staged_lock
        = File::Spec->catfile( $stage, 'licenses', 'native', 'lock.json' );
    _copy_staged( $lock_file, $staged_lock );
    return;
}

sub bundle_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(stage entry prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for libgd bundling";
        }
    }
    if ( !( $arg{entry}{name} =~ /\AGD-/xms ) ) {
        croak 'libgd bundling requires GD';
    }
    _check_prefix( $arg{prefix} );
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]GD[\\/]GD[.]dll\z}ixms )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak 'Expected one GD XS DLL, found ' . scalar @xs;
    }
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libgd.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libgd.dll' );
    _copy_staged( $source, $dest );
    return $dest;
}

sub _copy_staged {
    my ( $source, $dest ) = @ARG;
    if ( !( -s $source ) ) {
        croak "Missing libgd file $source";
    }
    if ( -e $dest ) {
        chmod WRITABLE_FILE_MODE, $dest
            or croak "Cannot make $dest writable: $OS_ERROR";
    }
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $OS_ERROR";
    return;
}

sub _read_lock_entry {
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
        = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq 'libgd' }
        @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock needs exactly one libgd entry';
    }
    my $entry = $entries[0];
    if ( !( ( $entry->{version} // q{} ) eq '2.3.3' ) ) {
        croak 'Unexpected libgd source version';
    }
    if ( !( ( $entry->{architecture} // q{} ) eq 'x64' ) ) {
        croak 'libgd source must target x64';
    }
    if ( !( ( $entry->{archive} // q{} ) eq 'libgd-2.3.3.tar.gz' ) ) {
        croak 'Unsafe libgd archive name';
    }
    if (!(  ( $entry->{url} // q{} ) eq
            'https://github.com/libgd/libgd/releases/download/gd-2.3.3/libgd-2.3.3.tar.gz'
        )
        )
    {
        croak 'Invalid libgd source URL';
    }
    if ( !( ( $entry->{sha256} // q{} ) =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid libgd SHA-256';
    }
    return $entry;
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

sub _extract_source {
    my ( $archive, $target, $entry ) = @ARG;
    my $root = 'libgd-' . $entry->{version};
    my $tar  = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read libgd source archive $archive";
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
            croak "Unexpected libgd archive entry $name";
        }
        if ( $item->is_symlink || $item->is_hardlink ) {
            croak "Unsafe link $name in $archive";
        }
    }
    my $before = getcwd();
    chdir $target or croak "Cannot enter $target: $OS_ERROR";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $EVAL_ERROR;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( !($okay) ) {
        croak $error;
    }
    my $source = File::Spec->catdir( $target, $root );
    if ( !( -d $source ) ) {
        croak "libgd archive did not create $source";
    }
    return $source;
}

sub _check_prefix {
    my ($prefix) = @ARG;
    for my $name (
        qw(include/gd.h include/gd_io.h lib/libgd.lib lib/gd.lib bin/libgd.dll)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing libgd build file $path";
        }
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
        croak "Cannot resolve libgd work directory $tree";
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
