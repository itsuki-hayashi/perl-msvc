#ifndef PDL_MSVC_COMPLEX_COMPAT_H
#define PDL_MSVC_COMPLEX_COMPAT_H
#include <complex.h>
#include <math.h>
#ifdef I
#undef I
#endif
#define I __builtin_complex(0.0, 1.0)
#ifdef complex
#undef complex
#endif
#define complex _Complex
#define crealf(z) __real__(z)
#define cimagf(z) __imag__(z)
#define creal(z) __real__(z)
#define cimag(z) __imag__(z)
#define creall(z) __real__(z)
#define cimagl(z) __imag__(z)
#define conj(z) __builtin_complex(__real__(z), -__imag__(z))
#define carg(z) atan2(__imag__(z), __real__(z))
static inline float _Complex pdl_msvc_csqrtf(float _Complex value) {
  _Fcomplex in = {{__real__(value), __imag__(value)}};
  _Fcomplex out = csqrtf(in);
  return __builtin_complex(out._Val[0], out._Val[1]);
}
static inline double _Complex pdl_msvc_csqrt(double _Complex value) {
  _Dcomplex in = {{__real__(value), __imag__(value)}};
  _Dcomplex out = csqrt(in);
  return __builtin_complex(out._Val[0], out._Val[1]);
}
static inline long double _Complex pdl_msvc_csqrtl(long double _Complex value) {
  _Lcomplex in = {{__real__(value), __imag__(value)}};
  _Lcomplex out = csqrtl(in);
  return __builtin_complex(out._Val[0], out._Val[1]);
}
#define csqrt(z) _Generic((z), \
  float _Complex: pdl_msvc_csqrtf, \
  double _Complex: pdl_msvc_csqrt, \
  long double _Complex: pdl_msvc_csqrtl)(z)

#define PDL_MSVC_WRAP_UNARY(name) \
static inline float _Complex pdl_msvc_##name##f(float _Complex value) { \
  _Fcomplex in = {{__real__(value), __imag__(value)}}; \
  _Fcomplex out = c##name##f(in); \
  return __builtin_complex(out._Val[0], out._Val[1]); \
} \
static inline double _Complex pdl_msvc_##name(double _Complex value) { \
  _Dcomplex in = {{__real__(value), __imag__(value)}}; \
  _Dcomplex out = c##name(in); \
  return __builtin_complex(out._Val[0], out._Val[1]); \
} \
static inline long double _Complex pdl_msvc_##name##l(long double _Complex value) { \
  _Lcomplex in = {{__real__(value), __imag__(value)}}; \
  _Lcomplex out = c##name##l(in); \
  return __builtin_complex(out._Val[0], out._Val[1]); \
}
PDL_MSVC_WRAP_UNARY(sin)
PDL_MSVC_WRAP_UNARY(cos)
PDL_MSVC_WRAP_UNARY(exp)
PDL_MSVC_WRAP_UNARY(log)
PDL_MSVC_WRAP_UNARY(log10)
PDL_MSVC_WRAP_UNARY(acos)
PDL_MSVC_WRAP_UNARY(asin)
PDL_MSVC_WRAP_UNARY(atan)
PDL_MSVC_WRAP_UNARY(cosh)
PDL_MSVC_WRAP_UNARY(sinh)
PDL_MSVC_WRAP_UNARY(tan)
PDL_MSVC_WRAP_UNARY(tanh)
PDL_MSVC_WRAP_UNARY(acosh)
PDL_MSVC_WRAP_UNARY(asinh)
PDL_MSVC_WRAP_UNARY(atanh)

static inline float _Complex pdl_msvc_asin_fixedf(float _Complex value) {
  float x = __real__(value);
  if (__imag__(value) == 0.0f && fabsf(x) > 1.0f)
    return __builtin_complex(copysignf(acosf(-1.0f) / 2.0f, x),
      copysignf(acoshf(fabsf(x)), __imag__(value)));
  return pdl_msvc_asinf(value);
}
static inline double _Complex pdl_msvc_asin_fixed(double _Complex value) {
  double x = __real__(value);
  if (__imag__(value) == 0.0 && fabs(x) > 1.0)
    return __builtin_complex(copysign(acos(-1.0) / 2.0, x),
      copysign(acosh(fabs(x)), __imag__(value)));
  return pdl_msvc_asin(value);
}
static inline long double _Complex pdl_msvc_asin_fixedl(long double _Complex value) {
  long double x = __real__(value);
  if (__imag__(value) == 0.0L && fabsl(x) > 1.0L)
    return __builtin_complex(copysignl(acosl(-1.0L) / 2.0L, x),
      copysignl(acoshl(fabsl(x)), __imag__(value)));
  return pdl_msvc_asinl(value);
}

#define PDL_MSVC_GENERIC_UNARY(name, z) _Generic((z), \
  float _Complex: pdl_msvc_##name##f, \
  double _Complex: pdl_msvc_##name, \
  long double _Complex: pdl_msvc_##name##l, \
  default: name)(z)
#define sin(z) PDL_MSVC_GENERIC_UNARY(sin, z)
#define cos(z) PDL_MSVC_GENERIC_UNARY(cos, z)
#define exp(z) PDL_MSVC_GENERIC_UNARY(exp, z)
#define log(z) PDL_MSVC_GENERIC_UNARY(log, z)
#define log10(z) PDL_MSVC_GENERIC_UNARY(log10, z)
#define acos(z) PDL_MSVC_GENERIC_UNARY(acos, z)
#define asin(z) _Generic((z), \
  float _Complex: pdl_msvc_asin_fixedf, \
  double _Complex: pdl_msvc_asin_fixed, \
  long double _Complex: pdl_msvc_asin_fixedl, \
  default: asin)(z)
#define atan(z) PDL_MSVC_GENERIC_UNARY(atan, z)
#define cosh(z) PDL_MSVC_GENERIC_UNARY(cosh, z)
#define sinh(z) PDL_MSVC_GENERIC_UNARY(sinh, z)
#define tan(z) PDL_MSVC_GENERIC_UNARY(tan, z)
#define tanh(z) PDL_MSVC_GENERIC_UNARY(tanh, z)
#define acosh(z) PDL_MSVC_GENERIC_UNARY(acosh, z)
#define asinh(z) PDL_MSVC_GENERIC_UNARY(asinh, z)
#define atanh(z) PDL_MSVC_GENERIC_UNARY(atanh, z)
#define sqrt(z) _Generic((z), \
  float _Complex: pdl_msvc_csqrtf, \
  double _Complex: pdl_msvc_csqrt, \
  long double _Complex: pdl_msvc_csqrtl, \
  default: sqrt)(z)

static inline float _Complex pdl_msvc_powf(float _Complex x, float _Complex y) {
  _Fcomplex a = {{__real__(x), __imag__(x)}};
  _Fcomplex b = {{__real__(y), __imag__(y)}};
  _Fcomplex out = cpowf(a, b);
  return __builtin_complex(out._Val[0], out._Val[1]);
}
static inline double _Complex pdl_msvc_pow(double _Complex x, double _Complex y) {
  _Dcomplex a = {{__real__(x), __imag__(x)}};
  _Dcomplex b = {{__real__(y), __imag__(y)}};
  _Dcomplex out = cpow(a, b);
  return __builtin_complex(out._Val[0], out._Val[1]);
}
static inline long double _Complex pdl_msvc_powl(long double _Complex x, long double _Complex y) {
  _Lcomplex a = {{__real__(x), __imag__(x)}};
  _Lcomplex b = {{__real__(y), __imag__(y)}};
  _Lcomplex out = cpowl(a, b);
  return __builtin_complex(out._Val[0], out._Val[1]);
}
#define pow(x, y) _Generic((x), \
  float _Complex: pdl_msvc_powf, \
  double _Complex: pdl_msvc_pow, \
  long double _Complex: pdl_msvc_powl, \
  default: pow)(x, y)

static inline float pdl_msvc_absf(float _Complex value) {
  _Fcomplex in = {{__real__(value), __imag__(value)}};
  return cabsf(in);
}
static inline double pdl_msvc_abs(double _Complex value) {
  _Dcomplex in = {{__real__(value), __imag__(value)}};
  return cabs(in);
}
static inline long double pdl_msvc_absl(long double _Complex value) {
  _Lcomplex in = {{__real__(value), __imag__(value)}};
  return cabsl(in);
}
#define fabs(z) _Generic((z), \
  float _Complex: pdl_msvc_absf, \
  double _Complex: pdl_msvc_abs, \
  long double _Complex: pdl_msvc_absl, \
  default: fabs)(z)
#endif

