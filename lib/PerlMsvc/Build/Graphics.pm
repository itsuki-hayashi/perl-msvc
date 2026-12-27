package PerlMsvc::Build::Graphics;

use strict;
use warnings;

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
    my (%arg)    = @_;
    my $source   = $arg{source} // croak 'Missing GD source directory';
    my $makefile = File::Spec->catfile( $source, 'Makefile' );
    croak "Missing generated GD Makefile $makefile" unless -s $makefile;

    # NMAKE invokes Perl with unquoted slash paths for PL_FILES on Windows.
    replace_once(
        $makefile,
        '$(PERLRUN) lib/GD/Image_pm.PL lib/GD/Image.pm',
        '$(PERLRUN) "lib/GD/Image_pm.PL" "lib/GD/Image.pm"'
    );
    replace_once(
        $makefile,
        '$(PERLRUNINST) bdf_scripts/bdf2gdfont_pl.PL bdf_scripts/bdf2gdfont.pl',
        '$(PERLRUNINST) "bdf_scripts/bdf2gdfont_pl.PL" "bdf_scripts/bdf2gdfont.pl"'
    );
    return;
}

sub prepare_for_entry {
    my (%arg) = @_;
    for my $key (qw(root out stage entry run)) {
        croak "Missing $key for libgd preparation" unless defined $arg{$key};
    }
    croak 'run must be a code reference' unless ref $arg{run} eq 'CODE';
    croak 'libgd preparation requires GD'
        unless $arg{entry}{name} =~ /\AGD-/x;
    croak 'libgd preparation requires native kind libgd'
        unless ( $arg{entry}{native} // q{} ) eq 'libgd';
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
        my $path = File::Spec->catfile( $zlib, split m{/}x, $name );
        croak "Missing libgd zlib prerequisite $path" unless -s $path;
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
            GD_INC  => '-I"' . $include . '"',
            GD_LIBS => '-L"' . $lib . '" -lgd',
            PATH    => $bin . ';' . ( $ENV{PATH} // q{} ),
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
    my ( $install, $prefix ) = @_;
    my $installed_include = File::Spec->catdir( $install, 'include' );
    opendir my $headers, $installed_include
        or croak "Cannot list libgd headers $installed_include: $!";
    my @headers = grep {/\.h\z/ix} readdir $headers;
    closedir $headers
        or croak "Cannot close libgd headers $installed_include: $!";
    my %headers = map { $_ => 1 } @headers;
    croak 'Missing installed gd.h and gd_io.h'
        unless $headers{'gd.h'} && $headers{'gd_io.h'};
    my $include = File::Spec->catdir( $prefix, 'include' );
    make_path($include);

    for my $name (@headers) {
        my $from = File::Spec->catfile( $installed_include, $name );
        my $to   = File::Spec->catfile( $include,           $name );
        copy( $from, $to ) or croak "Cannot stage libgd header $to: $!";
    }
    for my $name (qw(lib/libgd.lib bin/libgd.dll)) {
        my $from = File::Spec->catfile( $install, split m{/}x, $name );
        my $to   = File::Spec->catfile( $prefix,  split m{/}x, $name );
        croak "Missing libgd build output $from" unless -s $from;
        make_path( dirname($to) );
        copy( $from, $to ) or croak "Cannot stage libgd file $to: $!";
    }
    my $gd_lib = File::Spec->catfile( $prefix, 'lib', 'gd.lib' );
    copy( File::Spec->catfile( $prefix, 'lib', 'libgd.lib' ), $gd_lib )
        or croak "Cannot stage libgd import alias $gd_lib: $!";
    _check_prefix($prefix);
    return;
}

sub _stage_license {
    my ( $source, $stage, $lock_file ) = @_;
    my $license_dir
        = File::Spec->catdir( $stage, 'licenses', 'native', 'libgd' );
    make_path($license_dir);
    my $license = File::Spec->catfile( $source, 'COPYING' );
    croak "Missing libgd license $license" unless -s $license;
    _copy_staged( $license, File::Spec->catfile( $license_dir, 'COPYING' ) );
    my $staged_lock
        = File::Spec->catfile( $stage, 'licenses', 'native', 'lock.json' );
    _copy_staged( $lock_file, $staged_lock );
    return;
}

sub bundle_for_entry {
    my (%arg) = @_;
    for my $key (qw(stage entry prefix)) {
        croak "Missing $key for libgd bundling" unless defined $arg{$key};
    }
    croak 'libgd bundling requires GD' unless $arg{entry}{name} =~ /\AGD-/x;
    _check_prefix( $arg{prefix} );
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                push @xs, $File::Find::name
                    if $File::Find::name
                    =~ m{[\\/]auto[\\/]GD[\\/]GD\.dll\z}ix;
            }
        },
        $arg{stage}
    );
    croak 'Expected one GD XS DLL, found ' . scalar @xs unless @xs == 1;
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libgd.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libgd.dll' );
    _copy_staged( $source, $dest );
    return $dest;
}

sub _copy_staged {
    my ( $source, $dest ) = @_;
    croak "Missing libgd file $source" unless -s $source;
    if ( -e $dest ) {
        chmod 0644, $dest or croak "Cannot make $dest writable: $!";
    }
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $!";
    return;
}

sub _read_lock_entry {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $@";
    croak 'Native lock needs a libraries array'
        unless ref $lock->{libraries} eq 'ARRAY';
    my @entries
        = grep { ref $_ eq 'HASH' && ( $_->{id} // q{} ) eq 'libgd' }
        @{ $lock->{libraries} };
    croak 'Native lock needs exactly one libgd entry' unless @entries == 1;
    my $entry = $entries[0];
    croak 'Unexpected libgd source version'
        unless ( $entry->{version} // q{} ) eq '2.3.3';
    croak 'libgd source must target x64'
        unless ( $entry->{architecture} // q{} ) eq 'x64';
    croak 'Unsafe libgd archive name'
        unless ( $entry->{archive} // q{} ) eq 'libgd-2.3.3.tar.gz';
    croak 'Invalid libgd source URL'
        unless ( $entry->{url} // q{} ) eq
        'https://github.com/libgd/libgd/releases/download/gd-2.3.3/libgd-2.3.3.tar.gz';
    croak 'Invalid libgd SHA-256'
        unless ( $entry->{sha256} // q{} ) =~ /\A[0-9a-f]{64}\z/x;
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

sub _extract_source {
    my ( $archive, $target, $entry ) = @_;
    my $root = 'libgd-' . $entry->{version};
    my $tar  = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read libgd source archive $archive";
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        croak "Unsafe entry $name in $archive"
            if $name =~ m{\A[/\\]}x
            || $name =~ m{[\\]}x
            || $name =~ m{\A[A-Za-z]:}x
            || $name =~ m{(?:\A|/)\.\.(?:/|\z)}x;
        croak "Unexpected libgd archive entry $name"
            unless $name eq $root || index( $name, "$root/" ) == 0;
        croak "Unsafe link $name in $archive"
            if $item->is_symlink || $item->is_hardlink;
    }
    my $before = getcwd();
    chdir $target or croak "Cannot enter $target: $!";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $@;
    chdir $before or croak "Cannot return to $before: $!";
    croak $error unless $okay;
    my $source = File::Spec->catdir( $target, $root );
    croak "libgd archive did not create $source" unless -d $source;
    return $source;
}

sub _check_prefix {
    my ($prefix) = @_;
    for my $name (
        qw(include/gd.h include/gd_io.h lib/libgd.lib lib/gd.lib bin/libgd.dll)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}x, $name );
        croak "Missing libgd build file $path" unless -s $path;
    }
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve libgd work directory $tree"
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
