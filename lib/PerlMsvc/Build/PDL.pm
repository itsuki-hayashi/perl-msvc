package PerlMsvc::Build::PDL;

use strict;
use warnings;

use Carp                  qw(croak);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Path            qw(make_path);
use File::Spec            ();
use PerlMsvc::Build::Util qw(capture replace_once);

sub prepare_source {
    my (%arg)    = @_;
    my $source   = $arg{source} // croak 'PDL source is required';
    my $root     = $arg{root}   // croak 'Project root is required';
    my $makefile = File::Spec->catfile( $source, 'Makefile.PL' );
    my $dev      = File::Spec->catfile( $source, qw(lib PDL Core Dev.pm) );
    my $util     = File::Spec->catfile( $source, qw(lib PDL Core pdlutil.c) );
    my $math     = File::Spec->catfile( $source, qw(lib PDL Math.pd) );
    my $ops      = File::Spec->catfile( $source, qw(lib PDL Ops.pd) );
    my $eigens
        = File::Spec->catfile( $source, qw(lib PDL MatrixOps eigens.c) );

    # NMAKE must pass both generated script paths as single Perl arguments.
    replace_once(
        $dev,
        q{$perlrun \"$pp_call_arg\" $src},
        q{$perlrun \"$pp_call_arg\" \"$src\"}
    );

    # clang-cl supports C99 complex values; the Windows CRT exposes structs.
    replace_once(
        $makefile,
        q{my $ccflags =  $Config{ccflags};},
        q{my $ccflags =  $Config{ccflags};} . "\n"
            . q{$ccflags .= ' /FI"' . File::Spec->rel2abs('pdl-msvc-complex.h') . '"';}
    );
    replace_once(
        $makefile,
        q{my $libs_string = "$pthread_library ".get_maths_libs();},
        q{my $libs_string = "$pthread_library ".get_maths_libs();} . "\n"
            . q{$libs_string .= ' "' . $ENV{PDL_MSVC_BUILTINS} . '"';}
    );
    replace_once( $makefile, 'my @pd_srcs;', <<'PROCESS_PL' );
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
        q{return $got_complex{$func} = 0 if $func !~ /[a-z]/;},
        q{return $got_complex{$func} = 0 if $func !~ /[a-z]/;} . "\n"
            . q{  return $got_complex{$func} = 1 if $^O eq 'MSWin32' && $func =~ /\A(?:acos|asin|atan|cosh|sinh|tan|tanh|acosh|asinh|atanh|pow|sqrt|log)\z/;}
    );
    replace_once( $math, 'tmp = c$func(tmp);', 'tmp = $func(tmp);' );

    replace_once( $ops, '#include <tgmath.h>', '#include <math.h>' );
    replace_once(
        $ops,
        q{return 0 if $func !~ /[a-z]/;},
        q{return 0 if $func !~ /[a-z]/;} . "\n"
            . q{  return 1 if $^O eq 'MSWin32' && $func =~ /\A(?:pow|sqrt|sin|cos|exp|log|log10)\z/;}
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
        or croak "Cannot copy PDL compatibility header from $header: $!";
    return;
}

sub build_options {
    my $vs = $ENV{VSINSTALLDIR}
        or croak 'VSINSTALLDIR is required to build PDL with clang-cl';
    my $clang
        = File::Spec->catfile( $vs, qw(VC Tools Llvm x64 bin clang-cl.exe) );
    croak "VS clang-cl is missing: $clang" unless -f $clang;
    my $resource = capture( $clang, '-print-resource-dir' );
    $resource =~ s/\s+\z//x;
    my $builtins = File::Spec->catfile( $resource,
        qw(lib windows clang_rt.builtins-x86_64.lib) );
    croak "VS clang compiler-rt library is missing: $builtins"
        unless -f $builtins;
    return {
        env => {
            PATH => dirname($clang) . ';' . ( $ENV{PATH} // q{} ),
            POSIX_THREADS_LIBS => q{},
            PDL_MSVC_BUILTINS  => $builtins,
        },
        makefile_args => ['CC=clang-cl'],
    };
}

sub bundle_support {
    my (%arg)   = @_;
    my $stage   = $arg{stage} // croak 'PDL stage is required';
    my $root    = $arg{root}  // croak 'Project root is required';
    my $include = File::Spec->catdir( $stage, qw(site lib PDL Core) );
    make_path($include);
    my $header = File::Spec->catfile( $root, 'assets', 'pdl-msvc-complex.h' );
    copy( $header, File::Spec->catfile( $include, 'pdl-msvc-complex.h' ) )
        or croak "Cannot stage PDL compatibility header: $!";
    my $notice
        = File::Spec->catdir( $stage, qw(licenses native llvm-compiler-rt) );
    make_path($notice);

    for my $name (qw(LICENSE.TXT SOURCE.txt)) {
        my $from = File::Spec->catfile( $root, 'assets', 'llvm-compiler-rt',
            $name );
        copy( $from, File::Spec->catfile( $notice, $name ) )
            or croak "Cannot stage $from: $!";
    }
    return;
}

1;
