/* C ABI of the Chartizer Rust core (core/chartizer-ffi/src). Hand-written, kept in sync with every
 * `pub extern "C" fn` there: scripts/build-rust-core.sh refuses to build when a function is missing from this file
 * (cbindgen isn't required). Strings are UTF-8; every returned string is released with cz_free. Flags are int32
 * (0 / 1). Data calls block: call them off the UI thread. A chart handle is not thread-safe. */
#ifndef CHARTIZER_FFI_H
#define CHARTIZER_FFI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CzChart CzChart; /* opaque: chartizer_core::session::Session */

void cz_free(char *p);
char *cz_version(void);

/* A chart: load, view, studies, draw list. */
CzChart *cz_chart_new(int32_t dark);
void cz_chart_free(CzChart *h);
void cz_chart_set_dark(CzChart *h, int32_t dark);
char *cz_chart_symbol(CzChart *h);
char *cz_chart_interval(CzChart *h);
char *cz_chart_load(CzChart *h, const char *symbol, const char *interval, int32_t demo);
void cz_chart_set_type(CzChart *h, uint32_t index);
void cz_chart_set_studies(CzChart *h, const char *shorts);
void cz_chart_toggle_study(CzChart *h, const char *short_name, int32_t on);
void cz_chart_set_scale(CzChart *h, int32_t log, int32_t percent);
void cz_chart_pan(CzChart *h, double dx);
void cz_chart_zoom(CzChart *h, double factor);
void cz_chart_reset_view(CzChart *h);
void cz_chart_hover(CzChart *h, double x, double y);
char *cz_chart_legend(CzChart *h);
char *cz_chart_command(CzChart *h, const char *json);
char *cz_chart_render(CzChart *h, double width, double height);

/* AI control commands on a chart (h may be NULL for data commands). */
char *cz_control(CzChart *h, const char *json);

/* Stateless helpers, JSON in and out: {"fn": …}. The Swift apps' bridge uses the "swift.*" functions
 * (core/chartizer-ffi/src/swift_call.rs). */
char *cz_call(const char *json);

/* OptionMath without text in between: op 0 price, 1 greeks (out[0..5]: delta, gamma, theta, vega, rho),
 * 2 implied volatility (x = price; returns 0 when there is none), 3 ncdf(s), 4 npdf(s), 5 years(expiry s, from k).
 * x is the volatility for ops 0 and 1. out must hold 5 doubles. Returns 1, or -1 for an unknown op. */
int32_t cz_option_math(int32_t op, int32_t call, double s, double k, double t, double r, double q, double x, double *out);

char *cz_search(const char *query, const char *watchlist, int32_t online);
char *cz_catalog(void);
char *cz_quotes(const char *symbols);
char *cz_display(const char *symbol);
char *cz_format_price(double v);
char *cz_watchlists(const char *json, const char *seed);
char *cz_watchlist_apply(const char *json, const char *op);
char *cz_uuid(const char *seed);

#ifdef __cplusplus
}
#endif

#endif /* CHARTIZER_FFI_H */
