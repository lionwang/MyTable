// Minimal SkImageFilters declaration for the vendored prebuilt Skia.
//
// The vendored include tree ships only the headers the prebuilt libraries
// expose to zui, and `include/effects/` is not among them - but skia.lib
// does carry the symbol. This declares exactly the piece zui's glass effect
// uses, with the ABI of the pinned Skia (rust-skia 0.81.0, commit
// 5a0c6a2786961e45ee8d65843f694105b53d4e68): CropRect derives from
// std::optional<SkRect> and the tile-mode Blur overload is the one the
// library exports. Replace with the real upstream header when the vendor
// tree gains it.

#ifndef SkImageFilters_DEFINED
#define SkImageFilters_DEFINED

#include "include/core/SkImageFilter.h"
#include "include/core/SkRect.h"
#include "include/core/SkScalar.h"
#include "include/core/SkTileMode.h"
#include "include/core/SkTypes.h"

#include <optional>
#include <utility>

class SkBlender;
class SkColorFilter;
class SkMatrix;
class SkPicture;
class SkShader;
class SkImageFilter;

class SkImageFilters {
public:
    struct CropRect : public std::optional<SkRect> {
        CropRect() {}
        CropRect(const SkIRect& crop) : std::optional<SkRect>(SkRect::Make(crop)) {}
        CropRect(const SkRect& crop) : std::optional<SkRect>(crop) {}
        CropRect(const std::optional<SkRect>& crop) : std::optional<SkRect>(crop) {}
        CropRect(const std::nullopt_t&) : std::optional<SkRect>() {}
        // Backwards compatibility for when the APIs used to explicitly
        // accept "const SkRect*".
        CropRect(std::nullptr_t) {}
    };

    // Out-of-line in skia.lib (the exported symbol): blur the input with
    // the given Gaussian sigmas; kDecal tiles the edges, which is what a
    // backdrop blur wants.
    static sk_sp<SkImageFilter> Blur(SkScalar sigmaX, SkScalar sigmaY, SkTileMode tileMode,
                                     sk_sp<SkImageFilter> input, const CropRect& cropRect = {});
    // Convenience overload, inline in the upstream header too.
    static sk_sp<SkImageFilter> Blur(SkScalar sigmaX, SkScalar sigmaY, sk_sp<SkImageFilter> input,
                                     const CropRect& cropRect = {}) {
        return Blur(sigmaX, sigmaY, SkTileMode::kDecal, std::move(input), cropRect);
    }
};

#endif // SkImageFilters_DEFINED
