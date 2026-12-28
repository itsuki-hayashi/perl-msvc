package PerlMsvc::Build::Core;
use strict;
use warnings;
use English qw(-no_match_vars);
sub WRITABLE_FILE_MODE () { return oct '644'; }
sub DOLLAR_SIGN ()        { return q{$}; }
sub AT_SIGN ()            { return q{@}; }
sub BACKSLASH ()          { return q{\\}; }
our $VERSION = '0.1.0';
use Carp           qw(croak);
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use File::Find     qw(find);
use File::Path     qw(make_path remove_tree);
use File::Spec;
use Exporter              qw(import);
use PerlMsvc::Build::Util qw(run_in copy_tree replace_once write_file);
our @EXPORT_OK = qw(build_core patch_config package_metadata);

sub build_core {
    my (%arg)  = @ARG;
    my $root   = $arg{root};
    my $cctype = $arg{cctype};
    my $source = $arg{source};
    my $out    = $arg{out};
    my $work   = $arg{work};
    my $stage  = $arg{stage};
    my $test   = $arg{test};
    _remove_owned_tree( $work,  $out );
    _remove_owned_tree( $stage, $out );
    copy_tree( $source, $work );
    prepare_portable_sources($work);
    make_path($stage);
    my @make = (
        'nmake',          '/nologo',
        '/f',             'Makefile',
        "CCTYPE=$cctype", "INST_TOP=$stage",
        'INST_VER=',      'INST_ARCH=',
        'USE_NO_REGISTRY=define',
    );
    run_in( File::Spec->catdir( $work, 'win32' ), @make, 'all' );

    if ($test) {
        run_in( File::Spec->catdir( $work, 'win32' ), @make, 'test-notty' );
    }
    run_in( File::Spec->catdir( $work, 'win32' ), @make, 'installbare' );
    patch_config($stage);
    package_metadata( root => $root, source => $source, stage => $stage );
    return;
}

sub _remove_owned_tree {
    my ( $tree, $out ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $out_path  = abs_path($out);
    my $tree_path = abs_path($tree);
    if ( !( defined $out_path && defined $tree_path ) ) {
        croak "Cannot resolve removal target: $tree";
    }
    $out_path  =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $out_path . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside output directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

sub prepare_portable_sources {
    my ($tree) = @ARG;
    my $pl2bat = File::Spec->catfile( $tree, 'cpan', 'ExtUtils-PL2Bat',
        'lib', 'ExtUtils', 'PL2Bat.pm' );

    # Portable::Dist chooses Perl next to the launcher, then in ../../bin.
    # Fall back to PATH when running the generated launchers in a test tree.
    # Change the generator before NMAKE creates the core batch files; the
    # installed module will also generate portable CPAN launchers later.
    replace_once(
        $pl2bat,
        BACKSLASH . AT_SIGN . q{perl } . DOLLAR_SIGN . q<opts{otherargs}>,
        BACKSLASH
            . AT_SIGN
            . q{if exist "%~dp0perl.exe" ("%~dp0perl.exe" }
            . DOLLAR_SIGN
            . q<opts{otherargs}) else (if exist "%~dp0..>
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{..}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{bin}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . q{perl.exe" ("%~dp0..}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{..}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{bin}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . q{perl.exe" }
            . DOLLAR_SIGN
            . q<opts{otherargs}) else (perl >
            . DOLLAR_SIGN
            . q<opts{otherargs}))>
    );
    replace_once(
        $pl2bat,
        BACKSLASH . AT_SIGN . q{perl } . DOLLAR_SIGN . q<opts{ntargs}>,
        BACKSLASH
            . AT_SIGN
            . q{if exist "%~dp0perl.exe" ("%~dp0perl.exe" }
            . DOLLAR_SIGN
            . q<opts{ntargs}) else (if exist "%~dp0..>
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{..}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{bin}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . q{perl.exe" ("%~dp0..}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{..}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH . q{bin}
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . BACKSLASH
            . q{perl.exe" }
            . DOLLAR_SIGN
            . q<opts{ntargs}) else (perl >
            . DOLLAR_SIGN
            . q<opts{ntargs}))>
    );
    replace_once(
        $pl2bat,
        q{my }
            . DOLLAR_SIGN
            . q{start = }
            . DOLLAR_SIGN
            . q<Config{startperl};>,
        q{my } . q{$} . q{start = '#!perl';}
    );
    replace_once(
        $pl2bat,
        q{if ( not }
            . DOLLAR_SIGN
            . q{linedone and }
            . DOLLAR_SIGN
            . q<line =~ /^#!.*perl/ ) {>,
        q{if ( not }
            . DOLLAR_SIGN
            . q{linedone and }
            . DOLLAR_SIGN
            . q<line =~ /^#!.*perl/i ) {>
            . "\n\t\t\t"
            . DOLLAR_SIGN
            . q<line =~ s{^#!.*?perl(?:>
            . BACKSLASH
            . q{.exe)?(?=}
            . BACKSLASH . q{s|}
            . BACKSLASH
            . q<z)}{#!perl}i;>
    );
    my $runperl = File::Spec->catfile( $tree, 'win32', 'bin', 'runperl.pl' );
    replace_once(
        $runperl,
        q{exec "perl", "-x", } . DOLLAR_SIGN . q{0, } . AT_SIGN . q{ARGV;},
        q{exec }
            . DOLLAR_SIGN
            . q{^X, "-x", }
            . DOLLAR_SIGN . q{0, }
            . AT_SIGN
            . q{ARGV;}
    );
    my $perlivp = File::Spec->catfile( $tree, 'utils', 'perlivp.PL' );
    replace_once(
        $perlivp,
        q{my }
            . BACKSLASH
            . DOLLAR_SIGN
            . q{perlpath = '}
            . DOLLAR_SIGN
            . q{perlpath';},
        q{my }
            . BACKSLASH
            . DOLLAR_SIGN
            . q{perlpath = }
            . BACKSLASH
            . DOLLAR_SIGN . q{^X;}
    );
    replace_once(
        $perlivp,
        q{my }
            . DOLLAR_SIGN
            . q{perl_V = qx(}
            . DOLLAR_SIGN
            . q{perlpath -V);},
        q{my }
            . DOLLAR_SIGN
            . q{perl_V = qx("}
            . DOLLAR_SIGN
            . q{perlpath" -V);}
    );
    replace_once(
        $perlivp,
        AT_SIGN
            . q<INC = grep { length && >
            . DOLLAR_SIGN
            . q<_ ne '.' } split ' ', >
            . DOLLAR_SIGN
            . q{perl_V;},
        AT_SIGN
            . q<INC = grep { length && >
            . DOLLAR_SIGN
            . q<_ ne '.' } map { s/^>
            . BACKSLASH . q{s+|}
            . BACKSLASH . q{s+}
            . DOLLAR_SIGN
            . q<//gr } split />
            . BACKSLASH . q{n/, }
            . DOLLAR_SIGN
            . q{perl_V;}
    );

    # perlbug wraps a long Windows PATH across multiple report lines. The
    # upstream test recognizes PATH= but not its continuation lines.
    my $perlbug = File::Spec->catfile( $tree, 'lib', 'perlbug.t' );
    my $path_check
        = q{and !/(?:}
        . DOLLAR_SIGN . q{B|^}
        . BACKSLASH . q{s*}
        . BACKSLASH
        . q{S*PATH=)/};
    replace_once(
        $perlbug,
        $path_check . q{;},
        $path_check
            . q{ and index(}
            . DOLLAR_SIGN
            . q{ENV{PATH} // '', }
            . DOLLAR_SIGN
            . q{_) < 0;}
    );

    # Windows can briefly retain handles to files created by nmake install.
    # Retry the MakeMaker test cleanup so a transient sharing violation does
    # not leave an old PREFIX directory for the next assertion.
    my $make_maker_basic
        = File::Spec->catfile( $tree, 'cpan', 'ExtUtils-MakeMaker', 't',
        'basic.t' );
    replace_once(
        $make_maker_basic,
        q{use File::Path;},
        <<'MAKE_MAKER_CLEANUP'
use File::Path;

sub rmtree_windows_retry {
    my ($path) = @_;
    my $attempts = $^O eq 'MSWin32' ? 10 : 1;
    for (1 .. $attempts) {
        rmtree($path);
        return if !-e $path;
        select undef, undef, undef, 0.2;
    }
    die "Cannot remove $path after $attempts attempts: $!";
}
MAKE_MAKER_CLEANUP
    );
    replace_once( $make_maker_basic, q{rmtree('elsewhere');},
        q{rmtree_windows_retry('elsewhere');} );
    replace_once(
        $make_maker_basic,
        q{rmtree('other');} . "\n}\n\nSKIP: {",
        q{rmtree_windows_retry('other');} . "\n}\n\nSKIP: {"
    );
    replace_once(
        $make_maker_basic,
        q{rmtree('other');} . "\n}\n\nmy (\$dist_test_out",
        q{rmtree_windows_retry('other');} . "\n}\n\nmy (\$dist_test_out"
    );

    # Core utilities and podlators both generate shell fallbacks from .PL.
    # Keep those fallbacks generic so no build directory enters a batch file.
    find(
        {   no_chdir => 1,
            wanted   => sub {
                my $file = $File::Find::name;
                if ( !( -f $file && $file =~ /[.]PL\z/xms ) ) {
                    return;
                }
                open my $in, '<:raw', $file
                    or croak "Cannot read $file: $OS_ERROR";
                local $INPUT_RECORD_SEPARATOR = undef;
                my $body = <$in>;
                close $in or croak 'Cannot close file: ' . $OS_ERROR;
                my $count = $body
                    =~ s/exec[ ][$]Config[{](?:perlpath|'perlpath')[}][ ]-S/exec perl -S/gxms;
                if ( !($count) ) {
                    return;
                }
                chmod WRITABLE_FILE_MODE, $file
                    or croak "Cannot make $file writable: $OS_ERROR";
                write_file( $file, $body );
            }
        },
        $tree
    );
    return;
}

sub patch_config {
    my ($prefix) = @ARG;
    my $file = File::Spec->catfile( $prefix, 'lib', 'Config.pm' );
    open my $in, '<:raw', $file or croak "Cannot read $file: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$in>;
    close $in or croak 'Cannot close file: ' . $OS_ERROR;
    if ( $body !~ /perl-msvc[ ]relocatable[ ]Config/xms ) {
        my $hex = unpack 'H*', $prefix;
        my $old
            = q{return exists }
            . DOLLAR_SIGN
            . q(self->{)
            . DOLLAR_SIGN
            . q<key} ? >
            . DOLLAR_SIGN
            . q(self->{)
            . DOLLAR_SIGN
            . q<key} : >
            . DOLLAR_SIGN
            . q{self->fetch_string(}
            . DOLLAR_SIGN
            . q{key);};
        my $new
            = q{my }
            . DOLLAR_SIGN
            . q{value = exists }
            . DOLLAR_SIGN
            . q(self->{)
            . DOLLAR_SIGN
            . q<key} ? >
            . DOLLAR_SIGN
            . q(self->{)
            . DOLLAR_SIGN
            . q<key} : >
            . DOLLAR_SIGN
            . q{self->fetch_string(}
            . DOLLAR_SIGN
            . q{key);}
            . "\n    return _perl_msvc_relocate(\$value);";
        my $count = ( $body =~ s/\Q$old\E/$new/xms );
        if ( !( $count == 1 ) ) {
            die "Cannot patch Config::FETCH in $file\n";
        }
        my $helper = <<"END_HELPER";
# perl-msvc relocatable Config
sub _perl_msvc_relocate {
    my (\$value) = \@_;
    return \$value unless defined \$value;
    my \$built_prefix = pack('H*', '$hex');
    my \$current_prefix = \$^X;
    \$current_prefix =~ s{[\\\\/]bin[\\\\/][^\\\\/]+\$}{}i;
    \$value =~ s/\\Q\$built_prefix\\E/\$current_prefix/ig;
    return \$value;
}

END_HELPER
        $body =~ s/\nsub[ ]FETCH[ ][{]/\n$helper\nsub FETCH {/xms
            or croak "Cannot insert Config helper\n";
        chmod WRITABLE_FILE_MODE, $file
            or croak "Cannot make $file writable: $OS_ERROR";
        write_file( $file, $body );
    }
    my $heavy = File::Spec->catfile( $prefix, 'lib', 'Config_heavy.pl' );
    open my $heavy_in, '<:raw', $heavy
        or croak "Cannot read $heavy: $OS_ERROR";
    my $heavy_body = <$heavy_in>;
    close $heavy_in or croak 'Cannot close file: ' . $OS_ERROR;
    if ( $heavy_body !~ /perl-msvc[ ]relocatable[ ]config_sh/xms ) {
        my $old_sh
            = q{substr }
            . DOLLAR_SIGN
            . q{Config_SH_expanded, 1, }
            . DOLLAR_SIGN
            . q{config_sh_len;};
        my $new_sh
            = '# perl-msvc relocatable config_sh'
            . "\n    "
            . q{Config::_perl_msvc_relocate(substr }
            . DOLLAR_SIGN
            . q{Config_SH_expanded, 1, }
            . DOLLAR_SIGN
            . q{config_sh_len);};
        my $count = ( $heavy_body =~ s/\Q$old_sh\E/$new_sh/xms );
        if ( !( $count == 1 ) ) {
            die "Cannot patch config_sh in $heavy\n";
        }
        my $old_re = q<return map { chomp; > . DOLLAR_SIGN . q<_ } grep>;
        my $new_re
            = q<return map { chomp; Config::_perl_msvc_relocate(>
            . DOLLAR_SIGN
            . q<_) } grep>;
        my $re_count = ( $heavy_body =~ s/\Q$old_re\E/$new_re/xms );
        if ( !( $re_count == 1 ) ) {
            croak "Cannot patch config_re in $heavy\n";
        }
        chmod WRITABLE_FILE_MODE, $heavy
            or croak "Cannot make $heavy writable: $OS_ERROR";
        write_file( $heavy, $heavy_body );
    }
    return;
}

sub package_metadata {
    my (%arg)  = @ARG;
    my $root   = $arg{root};
    my $from   = $arg{source};
    my $prefix = $arg{stage};
    if ( !( defined $root ) ) {
        croak 'Missing package root';
    }
    if ( !( defined $from ) ) {
        croak 'Missing Perl source';
    }
    if ( !( defined $prefix ) ) {
        croak 'Missing package stage';
    }
    _normalize_batch_shebangs($prefix);

    for my $name (qw(Artistic Copying README.win32)) {
        my $origin = File::Spec->catfile( $from,   $name );
        my $dest   = File::Spec->catfile( $prefix, $name );
        copy( $origin, $dest ) or croak "Cannot package $name: $OS_ERROR";
    }
    for my $name (qw(strawberry-5.42-target.json gui-target.json)) {
        my $manifest      = File::Spec->catfile( $root,   $name );
        my $manifest_dest = File::Spec->catfile( $prefix, $name );
        copy( $manifest, $manifest_dest )
            or croak
            "Cannot package distribution manifest $manifest: $OS_ERROR";
    }
    my $native_lock     = File::Spec->catfile( $root, 'native-lock.json' );
    my $native_licenses = File::Spec->catdir( $prefix, 'licenses', 'native' );
    make_path($native_licenses);
    my $native_lock_dest
        = File::Spec->catfile( $native_licenses, 'lock.json' );
    copy( $native_lock, $native_lock_dest )
        or croak "Cannot package native lock $native_lock: $OS_ERROR";
    write_file( File::Spec->catfile( $prefix, 'README-perl-msvc.txt' ),
        <<'README' );
Perl MSVC distribution (Perl 5.44.0, x64)

Extract this directory anywhere on Windows 11 or Windows Server 2025 (or
newer) and run bin\perl.exe directly.
The Microsoft Visual C++ Redistributable compatible with the build toolset is
required on the target computer. Building XS modules requires an x64 MSVC
Developer Command Prompt. CPAN modules install into this extracted tree.
The required 441-distribution inventory is in strawberry-5.42-target.json.
The additional four GUI distributions are listed in gui-target.json.
These distributions are bundled by default in this package. CPAN modules are
installed in site and are available through Perl's default module search path.
Prima, Tk, Tcl::Tk, and Win32::GUI need an interactive Windows desktop to
create windows. Tcl::Tk uses the bundled Tcl/Tk 9.1.0 runtime in bin and lib.
Prima has GIF support, and Tk has PNG and JPEG support. The optional old
Win32::GUI Grid extension is not built with this MSVC toolchain.
The same staged content is used for the portable ZIP and the MSI installer.
Starman is not included because it does not support native Windows.
Native runtime DLLs are placed at the verified load locations of their XS
consumers. The GMP, MPFR, and MPC runtime DLLs are also copied to bin for
build-time tools. Private XS directories are not added to the system PATH.
Native development files are shipped only where a relocated XS build can
discover them. The native source pins and licenses are included with the
package. Database servers are not included. Perl development files support
building compatible XS modules.
PDL XS extensions additionally need Visual Studio's x64 clang-cl, the
site\lib\PDL\Core\pdl-msvc-complex.h compatibility header forced into the
compile, and clang_rt.builtins-x86_64.lib on the link line.
Win32::EventLog is included. Sys::Syslog Event Log integration requires
separate Windows registration and is not enabled by this package.

Perl source: https://github.com/Perl/perl5 tag v5.44.0
OpenSSL source: https://github.com/openssl/openssl tag openssl-3.5.10
README
    return;
}

sub _normalize_batch_shebangs {
    my ($prefix) = @ARG;
    my $changed = 0;
    for my $directory (
        File::Spec->catdir( $prefix, 'bin' ),
        File::Spec->catdir( $prefix, 'site', 'bin' )
        )
    {
        if ( !( -d $directory ) ) { next; }
        find(
            {   no_chdir => 1,
                wanted   => sub {
                    my $file = $File::Find::name;
                    if ( !( -f $file && $file =~ /[.]bat\z/ixms ) ) {
                        return;
                    }
                    open my $in, '<:raw', $file
                        or croak "Cannot read $file: $OS_ERROR";
                    local $INPUT_RECORD_SEPARATOR = undef;
                    my $body = <$in>;
                    close $in or croak "Cannot close $file: $OS_ERROR";
                    my $count
                        = ( $body
                            =~ s{^([#]!)[[:alpha:]]:[^\r\n]*?perl(?:[.]exe)?(?=\s)}{$1perl}gixms
                        );
                    my $eval_line = qr{^([ \t]*eval[ \t]+'exec[ \t]+)}imxs;
                    my $perl_path
                        = qr{[[:alpha:]]:[^\r\n]*?[\\/]perl(?:[.]exe)?}ixms;
                    $count
                        += ( $body
                            =~ s{$eval_line$perl_path(?=[ \t]+-S[ \t])}{$1perl}gmxs
                        );

                    if ( !($count) ) {
                        return;
                    }
                    chmod WRITABLE_FILE_MODE, $file
                        or croak "Cannot make $file writable: $OS_ERROR";
                    write_file( $file, $body );
                    $changed += $count;
                }
            },
            $directory
        );
    }
    if ($changed) {
        print "Normalized $changed absolute Perl batch shebangs\n"
            or croak 'Cannot print: ' . $OS_ERROR;
    }
    return;
}
1;
