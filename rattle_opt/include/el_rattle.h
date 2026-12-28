#ifndef EL_RATTLE_H
#define EL_RATTLE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Baseline uncoalesced statusline evaluator (`el_base`).
 * Preconditions:
 *   - kinds_len, soffs_len, slens_len, dp_len, doffs_len, dlens_len >= n
 *   - For all j < n with kinds[j] == 0: soffs[j] + slens[j] <= sbuf_len
 *   - For all j < n with kinds[j] == 1: doffs[j] + dlens[j] <= dbuf_len
 *   - out_len >= sum of slens[j] (kind 0) + dlens[j] (kind 1)
 *   - out does not alias any input buffer
 * Returns bytes written to out.
 */
size_t el_rattle_render_items_base(
    size_t n,
    const uint8_t *kinds_ptr, size_t kinds_len,
    const size_t *soffs_ptr, size_t soffs_len,
    const size_t *slens_ptr, size_t slens_len,
    const uint8_t *sbuf_ptr, size_t sbuf_len,
    const uint8_t *dp_ptr, size_t dp_len,
    const size_t *doffs_ptr, size_t doffs_len,
    const size_t *dlens_ptr, size_t dlens_len,
    const uint8_t *dbuf_ptr, size_t dbuf_len,
    uint8_t *out_ptr, size_t out_len
);

/*
 * Compile a coalesced statusline evaluation plan (`el_opt`).
 * Preconditions:
 *   - kinds_len, soffs_len, slens_len, pkinds_len, poffs_len, plens_len, pdyn_len >= n
 *   - For all j < n with kinds[j] == 0: soffs[j] + slens[j] <= sbuf_len
 *   - pbuf_len >= sum of slens[j] for kind == 0
 *   - Output slices do not alias inputs or each other
 * Returns m <= n (number of compiled plan entries).
 */
size_t el_rattle_compile_plan_opt(
    size_t n,
    const uint8_t *kinds_ptr, size_t kinds_len,
    const size_t *soffs_ptr, size_t soffs_len,
    const size_t *slens_ptr, size_t slens_len,
    const uint8_t *sbuf_ptr, size_t sbuf_len,
    uint8_t *pkinds_ptr, size_t pkinds_len,
    size_t *poffs_ptr, size_t poffs_len,
    size_t *plens_ptr, size_t plens_len,
    size_t *pdyn_ptr, size_t pdyn_len,
    uint8_t *pbuf_ptr, size_t pbuf_len
);

/*
 * Evaluate a pre-compiled coalesced plan (`el_opt`).
 * Preconditions:
 *   - Plan arrays produced by el_rattle_compile_plan_opt with length >= m
 *   - Dynamic arrays have length >= n and valid dbuf bounds for every dynamic item
 *   - out_len >= plan maximum byte length
 * Returns bytes written to out (byte-for-byte identical to el_rattle_render_items_base).
 */
size_t el_rattle_render_plan_opt(
    size_t m,
    size_t n,
    const uint8_t *pkinds_ptr, size_t pkinds_len,
    const size_t *poffs_ptr, size_t poffs_len,
    const size_t *plens_ptr, size_t plens_len,
    const size_t *pdyn_ptr, size_t pdyn_len,
    const uint8_t *pbuf_ptr, size_t pbuf_len,
    const uint8_t *dp_ptr, size_t dp_len,
    const size_t *doffs_ptr, size_t doffs_len,
    const size_t *dlens_ptr, size_t dlens_len,
    const uint8_t *dbuf_ptr, size_t dbuf_len,
    uint8_t *out_ptr, size_t out_len
);

/*
 * Combined compile + render entrypoint (`el_opt`).
 */
size_t el_rattle_compile_and_render_opt(
    size_t n,
    const uint8_t *kinds_ptr, size_t kinds_len,
    const size_t *soffs_ptr, size_t soffs_len,
    const size_t *slens_ptr, size_t slens_len,
    const uint8_t *sbuf_ptr, size_t sbuf_len,
    const uint8_t *dp_ptr, size_t dp_len,
    const size_t *doffs_ptr, size_t doffs_len,
    const size_t *dlens_ptr, size_t dlens_len,
    const uint8_t *dbuf_ptr, size_t dbuf_len,
    uint8_t *pkinds_ptr, size_t pkinds_len,
    size_t *poffs_ptr, size_t poffs_len,
    size_t *plens_ptr, size_t plens_len,
    size_t *pdyn_ptr, size_t pdyn_len,
    uint8_t *pbuf_ptr, size_t pbuf_len,
    uint8_t *out_ptr, size_t out_len
);

#ifdef __cplusplus
}
#endif

#endif /* EL_RATTLE_H */
