package PerlMsvc::Build::PDL;

use strict;
use warnings;
use English qw(-no_match_vars);
sub DOLLAR_SIGN () { return q{$}; }
sub AT_SIGN ()     { return q{@}; }
sub BACKSLASH ()   { return q{\\}; }
our $VERSION = '0.1.0';

use Carp                  qw(croak);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Path            qw(make_path);
use File::Spec            ();
use PerlMsvc::Build::Util qw(capture replace_once);

sub prepare_source {
    my (%arg)    = @ARG;
    my $source   = $arg{source} // croak 'PDL source is required';
    my $root     = $arg{root}   // croak 'Project root is required';
    my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
    my $dev      = File::Spec->catfile( $source, qw(lib PDL Core Dev.pm) );
    my $util     = File::Spec->catfile( $source, qw(lib PDL Core pdlutil.c) );
    my $math     = File::Spec->catfile( $source, qw(lib PDL Math.pd) );
    my $ops      = File::Spec->catfile( $source, qw(lib PDL Ops.pd) );
    my $eigens
        = File::Spec->catfile( $source, qw(lib PDL MatrixOps eigens.c) );
    my $perldl = File::Spec->catfile( $source, qw(script perldl) );
    my $startup
        = File::Spec->catfile( $source, qw(lib PDL default.perldlrc) );

    # The Windows launcher names a startup file that PDL does not install.
    replace_once(
        $perldl,
        q{  return "PDL/default.pdl" if } . DOLLAR_SIGN . q{^O =~ /win32/i;},
        q{  return "PDL/default.perldlrc" if }
            . DOLLAR_SIGN
            . q{^O =~ /win32/i;}
    );

    # A piped perldl session has no ReadLine object during startup.
    replace_once(
        $startup,
        q#if ( #
            . DOLLAR_SIGN
            . q#PERLDL::TERM->ReadLine() =~ /::Perl#
            . DOLLAR_SIGN
            . q#/ ) {#,
        q#if ( #
            . DOLLAR_SIGN
            . q#PERLDL::TERM && #
            . DOLLAR_SIGN
            . q#PERLDL::TERM->ReadLine() =~ /::Perl#
            . DOLLAR_SIGN
            . q#/ ) {#
    );

    # NMAKE must pass both generated script paths as single Perl arguments.
    replace_once(
        $dev,
        DOLLAR_SIGN
            . q{perlrun }
            . BACKSLASH . q{"}
            . DOLLAR_SIGN
            . q{pp_call_arg}
            . BACKSLASH . q{" }
            . DOLLAR_SIGN . q{src},
        DOLLAR_SIGN
            . q{perlrun }
            . BACKSLASH . q{"}
            . DOLLAR_SIGN
            . q{pp_call_arg}
            . BACKSLASH . q{" }
            . BACKSLASH . q{"}
            . DOLLAR_SIGN . q{src}
            . BACKSLASH . q{"}
    );

    # clang-cl supports C99 complex values; the Windows CRT exposes structs.
    replace_once(
        $makefile,
        q{my }
            . DOLLAR_SIGN
            . q{ccflags =  }
            . DOLLAR_SIGN
            . q<Config{ccflags};>,
        q{my }
            . DOLLAR_SIGN
            . q{ccflags =  }
            . DOLLAR_SIGN
            . q<Config{ccflags};> . "\n"
            . DOLLAR_SIGN
            . q{ccflags .= ' /FI"' . File::Spec->rel2abs('pdl-msvc-complex.h') . '"';}
    );
    replace_once(
        $makefile,
        q{my }
            . DOLLAR_SIGN
            . q{libs_string = "}
            . DOLLAR_SIGN
            . q{pthread_library ".get_maths_libs();},
        q{my }
            . DOLLAR_SIGN
            . q{libs_string = "}
            . DOLLAR_SIGN
            . q{pthread_library ".get_maths_libs();} . "\n"
            . DOLLAR_SIGN
            . q{libs_string .= ' "' . }
            . DOLLAR_SIGN
            . q<ENV{PDL_MSVC_BUILTINS} . '"';>
    );
    replace_once( $makefile, q{my } . AT_SIGN . q{pd_srcs;}, <<'PROCESS_PL' );
my @pd_srcs;
sub processPL {
  my ($self) = @_;
  my $rules = $self->SUPER::processPL;
  $rules =~ s{(\$\(PERLRUN\) )lib/PDL/Index\.pod\.PL lib/PDL/Index\.pod}{$1"lib/PDL/Index.pod.PL" "lib/PDL/Index.pod"}g;
  return $rules;
}
PROCESS_PL

    # PDL calls pthread helpers from code that is built without pthreads.
    replace_once(
        $util,
        "  } else {\n    size_t len = 0;",
        "  }\n#ifdef PDL_PTHREAD\n  else {\n    size_t len = 0;"
    );
    replace_once(
        $util,
        "    needs_free = 2;\n  }\n  PDLDEBUG_f",
        "    needs_free = 2;\n  }\n#endif\n  PDLDEBUG_f"
    );
    replace_once(
        $util,
        "  } else {\n    /* needs mutex-protected and de-Perl-ified */",
        "  }\n#ifdef PDL_PTHREAD\n  else {\n    /* needs mutex-protected and de-Perl-ified */"
    );
    replace_once(
        $util,
        "    pdl_pthread_free((void *)e.message);\n  }\n}",
        "    pdl_pthread_free((void *)e.message);\n  }\n#endif\n}"
    );

    # The shim supplies type-aware complex math missing from the CRT headers.
    replace_once( $math, '#include <tgmath.h>', '#include <math.h>' );
    replace_once(
        $math,
        q{return }
            . DOLLAR_SIGN
            . q<got_complex{>
            . DOLLAR_SIGN
            . q<func} = 0 if >
            . DOLLAR_SIGN
            . q{func !~ /[a-z]/;},
        q{return }
            . DOLLAR_SIGN
            . q<got_complex{>
            . DOLLAR_SIGN
            . q<func} = 0 if >
            . DOLLAR_SIGN
            . q{func !~ /[a-z]/;} . "\n"
            . q{  return }
            . DOLLAR_SIGN
            . q<got_complex{>
            . DOLLAR_SIGN
            . q<func} = 1 if >
            . DOLLAR_SIGN
            . q{^O eq 'MSWin32' && }
            . DOLLAR_SIGN
            . q{func =~ /}
            . BACKSLASH
            . q{A(?:acos|asin|atan|cosh|sinh|tan|tanh|acosh|asinh|atanh|pow|sqrt|log)}
            . BACKSLASH . q{z/;}
    );
    replace_once(
        $math,
        q{tmp = c} . DOLLAR_SIGN . q{func(tmp);},
        q{tmp = } . DOLLAR_SIGN . q{func(tmp);}
    );

    replace_once( $ops, '#include <tgmath.h>', '#include <math.h>' );
    replace_once(
        $ops,
        q{return 0 if } . DOLLAR_SIGN . q{func !~ /[a-z]/;},
        q{return 0 if }
            . DOLLAR_SIGN
            . q{func !~ /[a-z]/;} . "\n"
            . q{  return 1 if }
            . DOLLAR_SIGN
            . q{^O eq 'MSWin32' && }
            . DOLLAR_SIGN
            . q{func =~ /}
            . BACKSLASH
            . q{A(?:pow|sqrt|sin|cos|exp|log|log10)}
            . BACKSLASH . q{z/;}
    );
    replace_once(
        $ops,
        q{NoTgmath => 1, # glibc for at least GCC 8.3.0 won't tgmath log10 though 7.1.0 did},
        q{NoTgmath => 0, # MSVC compatibility header dispatches complex log10}
    );
    replace_once(
        $eigens,
        '#include <math.h>',
        "#include <math.h>\n#undef I"
    );

    my $header = File::Spec->catfile( $root, 'assets', 'pdl-msvc-complex.h' );
    copy( $header, File::Spec->catfile( $source, 'pdl-msvc-complex.h' ) )
        or croak
        "Cannot copy PDL compatibility header from $header: $OS_ERROR";
    return;
}

sub build_options {
    my $vs = $ENV{VSINSTALLDIR}
        or croak 'VSINSTALLDIR is required to build PDL with clang-cl';
    my $clang
        = File::Spec->catfile( $vs, qw(VC Tools Llvm x64 bin clang-cl.exe) );
    if ( !( -f $clang ) ) {
        croak "VS clang-cl is missing: $clang";
    }
    my $resource = capture( $clang, '-print-resource-dir' );
    $resource =~ s/\s+\z//xms;
    my $builtins = File::Spec->catfile( $resource,
        qw(lib windows clang_rt.builtins-x86_64.lib) );
    if ( !( -f $builtins ) ) {
        croak "VS clang compiler-rt library is missing: $builtins";
    }
    return {
        env => {
            PATH => dirname($clang) . q{;} . ( $ENV{PATH} // q{} ),
            POSIX_THREADS_LIBS => q{},
            PDL_MSVC_BUILTINS  => $builtins,
        },
        makefile_args => ['CC=clang-cl'],
    };
}

sub bundle_support {
    my (%arg)   = @ARG;
    my $stage   = $arg{stage} // croak 'PDL stage is required';
    my $root    = $arg{root}  // croak 'Project root is required';
    my $include = File::Spec->catdir( $stage, qw(site lib PDL Core) );
    make_path($include);
    my $header = File::Spec->catfile( $root, 'assets', 'pdl-msvc-complex.h' );
    copy( $header, File::Spec->catfile( $include, 'pdl-msvc-complex.h' ) )
        or croak "Cannot stage PDL compatibility header: $OS_ERROR";
    my $notice
        = File::Spec->catdir( $stage, qw(licenses native llvm-compiler-rt) );
    make_path($notice);

    for my $name (qw(LICENSE.TXT SOURCE.txt)) {
        my $from = File::Spec->catfile( $root, 'assets', 'llvm-compiler-rt',
            $name );
        copy( $from, File::Spec->catfile( $notice, $name ) )
            or croak "Cannot stage $from: $OS_ERROR";
    }
    return;
}

1;
