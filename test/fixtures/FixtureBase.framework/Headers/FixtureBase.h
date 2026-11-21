// A second framework whose header declares API that belongs to Fixture, the
// way CoreFoundation/CFCGTypes.h declares CoreGraphics' CGRect. Tests the
// `header_owner` semantics.

typedef struct FXSize { double width, height; } FXSize;
