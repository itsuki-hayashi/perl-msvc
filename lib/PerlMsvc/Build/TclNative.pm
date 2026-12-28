package PerlMsvc::Build::TclNative;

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
use File::Copy            qw(copy);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use IO::Uncompress::Unzip qw($UnzipError);
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(copy_tree replace_once);

our @EXPORT_OK = qw(prepare_for_entry bundle_for_entry);

my %source_pin = (
    tcl91 => {
        archive => 'tcl-core-9.1.0-8cd2141.tar.gz',
        commit  => '8cd214142108c3620d23a5bda1d928ddb0e4e7b8',
        id      => 'tcl91',
        root    => 'tcl-8cd214142108c3620d23a5bda1d928ddb0e4e7b8',
        sha256  =>
            'b7b79651d79f19daa1f54108969964a54b680a6d197a4a7b9c959cda7681524d',
        url =>
            'https://codeload.github.com/tcltk/tcl/tar.gz/8cd214142108c3620d23a5bda1d928ddb0e4e7b8',
        version => '9.1.0',
    },
    tk91 => {
        archive => 'tk-core-9.1.0-3f45110.tar.gz',
        commit  => '3f45110c0a568b70f2ebd5412f215e87d199bc7d',
        id      => 'tk91',
        root    => 'tk-3f45110c0a568b70f2ebd5412f215e87d199bc7d',
        sha256  =>
            '83cf78a6891484e9fadf0d5eeb5284c17d350fc0f65988dd58f1ca2c25c6b11b',
        url =>
            'https://codeload.github.com/tcltk/tk/tar.gz/3f45110c0a568b70f2ebd5412f215e87d199bc7d',
        version => '9.1.0',
    },
);

my %prepared;

sub prepare_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(root out stage entry target_perl run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for Tcl/Tk native build";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }
    if ( !( ref $arg{entry} eq 'HASH' ) ) {
        croak 'Invalid CPAN entry for Tcl/Tk build';
    }
    my $kind = $arg{entry}{native} // croak 'Missing Tcl/Tk native kind';
    if ( !( $kind eq 'tcl91' || $kind eq 'tk91' ) ) {
        croak "Unsupported Tcl/Tk native kind $kind";
    }

    my $work   = File::Spec->catdir( $arg{out}, 'work', 'native', 'tcltk' );
    my $prefix = File::Spec->catdir( $work,     'install' );
    my $key    = File::Spec->rel2abs($prefix);
    if ( !( $prepared{$key} ) ) {
        _prepare_native( \%arg, $work, $prefix );
        $prepared{$key} = 1;
    }
    _check_prefix($prefix);
    my $tclsh         = File::Spec->catfile( $prefix, 'bin', 'tclsh91.exe' );
    my @makefile_args = ( '--tclsh=' . $tclsh );
    if ( $kind eq 'tk91' ) {
        push @makefile_args, '--no-test-for-tk';
    }
    return {
        prefix => $prefix,
        env    => {
            PATH => File::Spec->catdir( $prefix, 'bin' ) . q{;}
                . ( $ENV{PATH} // q{} ),
        },
        unset_env     => [qw(TCL_LIBRARY TK_LIBRARY TCLLIBPATH)],
        makefile_args => \@makefile_args,
    };
}

sub bundle_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(stage entry prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for Tcl/Tk native bundle";
        }
    }
    if ( !( ref $arg{entry} eq 'HASH' ) ) {
        croak 'Invalid CPAN entry for Tcl/Tk bundle';
    }
    my $kind = $arg{entry}{native} // croak 'Missing Tcl/Tk native kind';
    if ( !( $kind eq 'tcl91' || $kind eq 'tk91' ) ) {
        croak "Unsupported Tcl/Tk native kind $kind";
    }
    my $prefix = $arg{prefix};
    _check_prefix($prefix);
    _remove_legacy_stage( $arg{stage} );

    my $stage_lib = File::Spec->catdir( $arg{stage}, 'lib' );
    my $sdk = File::Spec->catdir( $arg{stage}, 'site', 'native', 'tcltk' );
    my $sdk_bin = File::Spec->catdir( $sdk, 'bin' );
    my $sdk_lib = File::Spec->catdir( $sdk, 'lib' );
    make_path( $stage_lib, $sdk_bin, $sdk_lib );
    for my $name (
        qw(tcl91.dll tcl9tk91.dll libtommath.dll zlib1.dll tclsh91.exe wish91.exe)
        )
    {
        _copy_required(
            File::Spec->catfile( $prefix,  'bin', $name ),
            File::Spec->catfile( $sdk_bin, $name )
        );
    }
    for my $name (qw(tk9.1 dde1.5)) {
        my $from = File::Spec->catdir( $prefix, 'lib', $name );
        if ( !( -d $from ) ) {
            croak "Missing Tcl/Tk script library $from";
        }
        copy_tree( $from, File::Spec->catdir( $stage_lib, $name ) );
        copy_tree( $from, File::Spec->catdir( $sdk_lib,   $name ) );
    }
    for my $name (qw(libtcl9.1.0.zip libtk9.1.0.zip)) {
        _copy_required(
            File::Spec->catfile( $prefix,    'lib', $name ),
            File::Spec->catfile( $stage_lib, $name )
        );
        _copy_required(
            File::Spec->catfile( $prefix,  'lib', $name ),
            File::Spec->catfile( $sdk_lib, $name )
        );
    }
    replace_once(
        File::Spec->catfile( $stage_lib, 'tk9.1', 'pkgIndex.tcl' ),
        '[file join ' . DOLLAR_SIGN . 'dir .. .. bin tcl9tk91.dll]',
        '[file join '
            . DOLLAR_SIGN
            . 'dir .. .. site native tcltk bin tcl9tk91.dll]'
    );
    _expand_tk_scripts(
        File::Spec->catfile( $stage_lib, 'libtk9.1.0.zip' ),
        File::Spec->catdir( $stage_lib, 'tk9.1' )
    );

    copy_tree(
        File::Spec->catdir( $prefix, 'include' ),
        File::Spec->catdir( $sdk,    'include' )
    );
    for my $name (
        qw(tcl91.lib tclstub.lib tcl9tk91.lib tkstub.lib tommath.lib zdll.lib)
        )
    {
        _copy_required(
            File::Spec->catfile( $prefix,  'lib', $name ),
            File::Spec->catfile( $sdk_lib, $name )
        );
    }

    my $licenses
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'tcltk' );
    make_path($licenses);
    for my $name (
        qw(tcl-license.terms tk-license.terms zlib-LICENSE libtommath-LICENSE)
        )
    {
        _copy_required(
            File::Spec->catfile( $prefix,   'licenses', $name ),
            File::Spec->catfile( $licenses, $name )
        );
    }
    return;
}

sub _expand_tk_scripts {
    my ( $archive, $target ) = @ARG;
    my $zip = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot read Tk script archive $archive: $UnzipError";
    my $status = 1;
    while ( $status > 0 ) {
        my $name = $zip->getHeaderInfo->{Name};
        if (   $name !~ m{\Atk_library/(?!/)}xms
            || $name =~ m{(?:\A|/)[.][.](?:/|\z)}xms
            || $name =~ m{[\\]}xms )
        {
            croak "Unsafe Tk script archive entry $name";
        }
        my $relative = substr $name, length 'tk_library/';
        if ( $relative eq q{} || $relative =~ m{/\z}xms ) {
            $status = $zip->nextStream;
            next;
        }
        my @parts = split m{/}xms, $relative;
        my $file  = File::Spec->catfile( $target, @parts );
        my $parent
            = File::Spec->catdir( $target, @parts[ 0 .. $#parts - 1 ] );
        make_path($parent);
        my $body = q{};
        while (1) {
            my $count = $zip->read( my $buffer );
            if ( !defined $count ) {
                croak "Cannot read Tk script $name: $UnzipError";
            }
            if ( $count == 0 ) { last; }
            $body .= $buffer;
        }
        open my $fh, '>:raw', $file
            or croak "Cannot write Tk script $file: $OS_ERROR";
        print {$fh} $body
            or croak "Cannot write Tk script $file: $OS_ERROR";
        close $fh or croak "Cannot close Tk script $file: $OS_ERROR";
        $status = $zip->nextStream;
    }
    if ( $status < 0 ) {
        croak "Cannot read Tk script archive $archive: $UnzipError";
    }
    return;
}

sub _prepare_native {
    my ( $arg, $work, $prefix ) = @ARG;
    my $lock = _read_lock(
        File::Spec->catfile( $arg->{root}, 'native-lock.json' ) );
    my $stamp       = File::Spec->catfile( $prefix, '.source-sha256' );
    my $focus_patch = File::Spec->catfile( $arg->{root}, 'patches',
        'tk-9.1.0-windows-pointer-root-focus.patch' );
    my $wanted = join q{|},
        ( map { $lock->{$ARG}{sha256} } qw(tcl91 tk91) ),
        _file_sha256($focus_patch);
    if ( -f $stamp && _read_file($stamp) eq $wanted ) {
        _check_prefix($prefix);
        return;
    }

    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path($cache);
    my %archive;
    for my $id (qw(tcl91 tk91)) {
        $archive{$id} = _cached_archive( $lock->{$id}, $cache, $arg );
    }
    _remove_owned_tree( $work, $arg->{out} );
    my $source_dir = File::Spec->catdir( $work,       'source' );
    my $tcl_dir    = File::Spec->catdir( $source_dir, 'tcl91' );
    my $tk_dir     = File::Spec->catdir( $source_dir, 'tk91' );
    make_path( $tcl_dir, $tk_dir, $prefix );
    my $tcl_source = _extract_source( $archive{tcl91}, $tcl_dir,
        $source_pin{tcl91}{root} );
    my $tk_source
        = _extract_source( $archive{tk91}, $tk_dir, $source_pin{tk91}{root} );

    # https://core.tcl-lang.org/tk/tktview/ae18a4
    # Tk 9.1.0 passes PointerRoot to Tk_GetHWND on Windows and can crash.
    _patch_tk_focus( $arg, $tk_source );

    # The Tcl/Tk makefiles call git while creating build metadata. Ignore
    # incomplete Git config overrides inherited from the host environment.
    local $ENV{GIT_CONFIG_COUNT} = 0;
    my $tcl_win = File::Spec->catdir( $tcl_source, 'win' );
    $arg->{run}->(
        $tcl_win,  'nmake', '/nologo', '-f', 'makefile.vc',
        'release', 'MACHINE=AMD64'
    );
    $arg->{run}->(
        $tcl_win,  'nmake',         '/nologo', '-f', 'makefile.vc',
        'install', 'MACHINE=AMD64', "INSTALLDIR=$prefix"
    );
    my $tk_win = File::Spec->catdir( $tk_source, 'win' );
    $arg->{run}->(
        $tk_win,   'nmake',         '/nologo', '-f', 'makefile.vc',
        'release', 'MACHINE=AMD64', "TCLDIR=$tcl_source"
    );
    $arg->{run}->(
        $tk_win,         'nmake',
        '/nologo',       '-f',
        'makefile.vc',   'install',
        'MACHINE=AMD64', "TCLDIR=$tcl_source",
        "INSTALLDIR=$prefix"
    );

    my $licenses = File::Spec->catdir( $prefix, 'licenses' );
    make_path($licenses);
    for my $entry (
        [ $tcl_source, 'license.terms',       'tcl-license.terms' ],
        [ $tk_source,  'license.terms',       'tk-license.terms' ],
        [ $tcl_source, 'compat/zlib/LICENSE', 'zlib-LICENSE' ],
        [ $tcl_source, 'libtommath/LICENSE',  'libtommath-LICENSE' ]
        )
    {
        my ( $root, $relative, $dest ) = @{$entry};
        _copy_required(
            File::Spec->catfile( $root,     split m{/}xms, $relative ),
            File::Spec->catfile( $licenses, $dest ) );
    }
    _check_prefix($prefix);
    _write_file( $stamp, $wanted );
    return;
}

sub _read_lock {
    my ($file) = @ARG;
    my $body   = _read_file($file);
    my $lock   = eval { decode_json($body) };
    if ($EVAL_ERROR) {
        croak "Invalid native lock $file: $EVAL_ERROR";
    }
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak "Native lock lacks libraries: $file";
    }
    my %entry = map { $ARG->{id} => $ARG } @{ $lock->{libraries} };
    for my $id (qw(tcl91 tk91)) {
        my $got = $entry{$id}
            or croak "Native lock lacks $id source";
        for my $field (qw(id archive version url sha256)) {
            if (!(  defined $got->{$field}
                    && $got->{$field} eq $source_pin{$id}{$field}
                )
                )
            {
                croak "Wrong $id $field in native lock";
            }
        }
        if ( !( $got->{architecture} eq 'x64' ) ) {
            croak "Wrong $id architecture in native lock";
        }
    }
    return \%entry;
}

sub _patch_tk_focus {
    my ( $arg, $source ) = @ARG;
    my $patch = File::Spec->catfile( $arg->{root}, 'patches',
        'tk-9.1.0-windows-pointer-root-focus.patch' );
    if ( !( -s $patch ) ) {
        croak "Missing Tk 9.1.0 Windows focus patch $patch";
    }
    my $relative = File::Spec->abs2rel( $source, $arg->{root} );
    $relative =~ tr{\\}{/};
    local $ENV{GIT_CONFIG_COUNT} = 0;
    $arg->{run}->(
        $arg->{root},            'git', 'apply', '--check',
        "--directory=$relative", $patch
    );
    $arg->{run}
        ->( $arg->{root}, 'git', 'apply', "--directory=$relative", $patch );
    return;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @ARG;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$PID";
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
        1;
    } or do {
        my $error = $EVAL_ERROR;
        if ( -f $temp ) {
            unlink $temp;
        }
        croak $error;
    };
    return $archive;
}

sub _extract_source {
    my ( $archive, $target, $root ) = @ARG;
    my $tar = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read Tcl/Tk source archive $archive";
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
            croak "Unexpected Tcl/Tk archive entry $name";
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
        croak "Tcl/Tk archive did not create $source";
    }
    return $source;
}

sub _check_prefix {
    my ($prefix) = @ARG;
    for my $name (
        qw(tcl91.dll tcl9tk91.dll libtommath.dll zlib1.dll tclsh91.exe wish91.exe)
        )
    {
        my $path = File::Spec->catfile( $prefix, 'bin', $name );
        if ( !( -s $path ) ) {
            croak "Missing Tcl/Tk native binary $path";
        }
    }
    for my $relative (
        'lib/libtcl9.1.0.zip',        'lib/libtk9.1.0.zip',
        'lib/tk9.1/pkgIndex.tcl',     'lib/dde1.5/pkgIndex.tcl',
        'lib/tcl91.lib',              'lib/tcl9tk91.lib',
        'lib/tclstub.lib',            'lib/tkstub.lib',
        'include/tcl.h',              'include/tk.h',
        'licenses/tcl-license.terms', 'licenses/tk-license.terms',
        'licenses/zlib-LICENSE',      'licenses/libtommath-LICENSE'
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $relative );
        if ( !( -s $path ) ) {
            croak "Missing Tcl/Tk native file $path";
        }
    }
    return;
}

sub _remove_legacy_stage {
    my ($stage) = @ARG;
    my $base = abs_path($stage)
        or croak "Cannot resolve Tcl/Tk stage $stage";
    $base =~ tr{\\}{/};
    for my $relative (
        qw(bin/tcl86t.dll bin/tk86t.dll bin/tclsh86t.exe bin/wish86t.exe
        bin/tcl91.dll bin/tcl9tk91.dll bin/libtommath.dll bin/zlib1.dll
        bin/tclsh91.exe bin/wish91.exe
        lib/tcl8 lib/tcl8.6 lib/tk8.6 lib/dde1.4 lib/reg1.3
        site/native/tcltk)
        )
    {
        my $path = File::Spec->catfile( $stage, split m{/}xms, $relative );
        if ( !( -e $path ) ) { next; }
        my $resolved = abs_path($path)
            or croak "Cannot resolve legacy Tcl/Tk path $path";
        $resolved =~ tr{\\}{/};

        if ( !( index( lc($resolved), lc( $base . q{/} ) ) == 0 ) ) {
            croak "Refusing to remove path outside Tcl/Tk stage: $path";
        }
        if ( -d $path ) {
            remove_tree($path);
        }
        else {
            chmod WRITABLE_FILE_MODE, $path
                or croak "Cannot make $path writable: $OS_ERROR";
            unlink $path or croak "Cannot remove $path: $OS_ERROR";
        }
        if ( -e $path ) {
            croak "Cannot remove legacy Tcl/Tk path $path";
        }
    }
    return;
}

sub _read_file {
    my ($file) = @ARG;
    open my $fh, '<:raw', $file or croak "Cannot read $file: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $file: $OS_ERROR";
    return $body;
}

sub _write_file {
    my ( $path, $body ) = @ARG;
    open my $fh, '>:raw', $path or croak "Cannot write $path: $OS_ERROR";
    print {$fh} $body or croak 'Cannot print: ' . $OS_ERROR;
    close $fh         or croak "Cannot close $path: $OS_ERROR";
    return;
}

sub _ps_quote {
    my ($value) = @ARG;
    $value =~ s/'/''/gxms;
    return "'$value'";
}

sub _check_hash {
    my ( $path, $wanted ) = @ARG;
    my $got = _file_sha256($path);
    if ( !( $got eq $wanted ) ) {
        croak "SHA-256 mismatch for $path: expected $wanted, got $got";
    }
    return;
}

sub _file_sha256 {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    my $got = Digest::SHA->new(SHA256_BITS)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    return $got;
}

sub _copy_required {
    my ( $source, $dest ) = @ARG;
    if ( !( -s $source ) ) {
        croak "Missing native file $source";
    }
    if ( -e $dest ) {
        chmod WRITABLE_FILE_MODE, $dest
            or croak "Cannot make $dest writable: $OS_ERROR";
    }
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $OS_ERROR";
    return;
}

sub _remove_owned_tree {
    my ( $tree, $out ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $base = abs_path( File::Spec->catdir( $out, 'work', 'native' ) );
    my $path = abs_path($tree);
    if ( !( defined $base && defined $path ) ) {
        croak "Cannot resolve Tcl/Tk work directory $tree";
    }
    $base =~ tr{\\}{/};
    $path =~ tr{\\}{/};
    if ( !( index( lc($path), lc( $base . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside native work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove Tcl/Tk work directory $tree";
    }
    return;
}

1;
