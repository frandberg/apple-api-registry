// Test fixture for the extractor. Self-contained (no SDK headers), so the
// expected facts depend only on clang, not on the SDK.

#define FX_AVAILABLE(v) __attribute__((availability(macos, introduced = v)))
#define FX_DEPRECATED __attribute__((availability(macos, introduced = 10.0, deprecated = 10.15)))
// libclang doesn't expose swift_error; the extractor finds it by the SDK's
// macro name or the attribute written out.
#define NS_SWIFT_NOTHROW __attribute__((swift_error(none)))
#define FX_INNER __attribute__((objc_returns_inner_pointer))
// The SDK's -fbounds-safety annotations, which expand to nothing without it.
#define __counted_by(n)
#define __sized_by(n)
#define FX_OPTIONS(T, N) enum __attribute__((flag_enum, enum_extensibility(open))) N : T N; enum N : T

#import <FixtureBase/FixtureBase.h>

typedef signed char BOOL;
typedef long FXInteger;
typedef unsigned long FXUInteger;

// A two-bit field of FXOptions: an `option_field` in the semantics.
#define FXOptionModeShift 4
#define FXOptionModeMask (3UL << FXOptionModeShift)

typedef FX_OPTIONS(FXUInteger, FXOptions) {
    FXOptionNone = 0,
    FXOptionA = 1 << 0,
    FXOptionB = 1 << 1,
    FXOptionModeOne = 1 << FXOptionModeShift,
    FXOptionModeTwo = 2 << FXOptionModeShift,
    FXOptionAll = ~0UL,
};

// Ordinary flags with an "all" value: a `flags` entry records the check.
typedef FX_OPTIONS(FXUInteger, FXEdges) {
    FXEdgeTop = 1 << 0,
    FXEdgeBottom = 1 << 1,
    FXEdgeAll = FXEdgeTop | FXEdgeBottom,
};

// Only single bits: no entry needed.
typedef FX_OPTIONS(FXUInteger, FXSingleBits) {
    FXSingleBitOne = 1 << 0,
    FXSingleBitTwo = 1 << 1,
};

// Declared as options, but one value at a time: a `plain_enum`.
typedef FX_OPTIONS(unsigned int, FXKind) {
    FXKindOne = 1,
    FXKindTwo = 2,
    FXKindThree = 3,
};

typedef enum : FXInteger { FXSmall = -1, FXLarge = 0x7fffffffffffffff } FXSigned;

typedef struct FXPoint { double x, y; } FXPoint;
typedef struct FXRange { FXUInteger location; FXUInteger length; } FXRange;
typedef float fx_float4 __attribute__((ext_vector_type(4)));
typedef struct { fx_float4 columns[4]; } fx_float4x4;
struct FXBits {
    unsigned a : 3;
    unsigned b : 5;
    union { int i; float f; } u;
};

static const FXInteger FXConstant = 42;
extern const FXInteger FXExtern;
void FXFunction(const char *name, FXInteger count, ...);
__attribute__((overloadable)) void FXOverloaded(int);
__attribute__((overloadable)) void FXOverloaded(float);
typedef void FXCallback(int value);
FXSize FXMakeSize(double width, double height);
// Pointer + length parameters: `slice` semantics.
void FXFillPoints(FXPoint *__counted_by(count) points, FXUInteger count);
void FXHashBytes(const void *bytes __sized_by(length), FXUInteger length, unsigned char digest[32]);
double FXSum(const FXSize *origin, const double *values, FXUInteger count);
FXCallback *FXGetCallback(void);

@class NSError;

__attribute__((objc_root_class))
@interface FXObject
+ (instancetype)new;
- (instancetype)init;
@end

@interface NSError : FXObject
@end

@protocol FXProtocol
@property (nullable, strong) id protocolValue FX_AVAILABLE(10.10);
@optional
- (void)optionalMethod;
@end

@interface FXThing : FXObject <FXProtocol>
@property (nullable) void *innerPointer FX_INNER;
@property (nonnull, strong) FXObject *object FX_AVAILABLE(11.0);
@property (readonly) Class cls;
- (BOOL)doWork:(NSError *_Nullable *_Nullable)error;
- (BOOL)check:(NSError *_Nullable *_Nullable)error NS_SWIFT_NOTHROW;
- (BOOL)verify:(NSError *_Nullable *_Nullable)error __attribute__((swift_error(nonnull_error)));
- (void)log:(const char *)format, ...;
- (nullable __kindof FXObject *)kindOf;
- (id<FXProtocol>)proto FX_DEPRECATED;
- (void)block:(void (^)(int, FXObject *_Nonnull))handler;
- (void)setXs:(const double *_Nonnull)xs ys:(const double *_Nullable)ys count:(FXUInteger)count;
- (FXUInteger)getName:(char *_Nonnull)buffer maxLength:(FXUInteger)maxLength;
- (void)moveTo:(FXPoint *_Nonnull)point index:(FXUInteger)size;
- (void)getValues:(double *_Nonnull)values range:(FXRange)range;
@end

@interface FXThing (FXCategory)
- (void)categoryMethod;
@end
