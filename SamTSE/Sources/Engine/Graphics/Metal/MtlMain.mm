/* Copyright (c) 2002-2012 Croteam Ltd.
   Native Metal prototype renderer for Serious Engine 1.

This program is free software; you can redistribute it and/or modify
it under the terms of version 2 of the GNU General Public License as published by
the Free Software Foundation.


This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License along
with this program; if not, write to the Free Software Foundation, Inc.,
51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA. */

// Engine/Types.h defines BOOL as int32_t for C++, while the Objective-C
// runtime headers define BOOL as 'bool' when compiled as C++.  Both typedefs
// are unconditional, so include all engine headers first with BOOL renamed
// and only then pull in the Apple frameworks (and their definition of BOOL).
#define BOOL SEBOOL
#include <Engine/StdH.h>

#ifdef SE1_METAL

#include <Engine/Graphics/Metal/MtlMain.h>
#include <Engine/Graphics/GfxLibrary.h>
#include <Engine/Graphics/ViewPort.h>
#include <Engine/Base/Console.h>
#include <Engine/Base/ErrorReporting.h>
#include <Engine/Base/Translation.h>
#include <Engine/Base/Statistics_Internal.h>
#include <Engine/Graphics/GfxProfile.h>
#include <Engine/Graphics/Texture.h>

#include <SDL.h>

#undef BOOL

// Engine/StdH.h unconditionally undefines TARGET_OS_MAC on macOS (a leftover
// from the original SDL 1.x port).  The modern Apple frameworks need it.
#ifndef TARGET_OS_MAC
#define TARGET_OS_MAC 1
#endif

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

// Use the engine's BOOL (SEBOOL) for the rest of this file. The SDK headers
// are already parsed and include-guarded, so there is no conflict.
#define BOOL SEBOOL

#include <unordered_map>
#include <vector>
#include <string.h>
#include <float.h>

// State that lives in the engine (Gfx_wrapper.cpp).
extern BOOL GFX_abTexture[GFX_MAXTEXUNITS];
extern INDEX GFX_iTexModulation[GFX_MAXTEXUNITS];
extern INDEX GFX_iActiveTexUnit;
extern BOOL GFX_bViewMatrix;
extern BOOL GFX_bColorArray;
extern BOOL GFX_bClipPlane;
extern FLOAT GFX_fMinDepthRange;
extern FLOAT GFX_fMaxDepthRange;

// Matrices of the Metal backend (Gfx_Metal.mm).
extern FLOAT MtlProjectionMatrix[16];
extern FLOAT MtlViewMatrix[16];

// Must match MtlDrawUniforms in the MSL source above byte for byte.
struct alignas(16) MtlDrawUniforms
{
  FLOAT textureMatrices[GFX_MAXTEXUNITS][16];
  FLOAT constantColor[4];
  FLOAT clipPlane[4];
  FLOAT colorScale;
  unsigned int useVertexColor;
  unsigned int clipPlaneEnabled;
  FLOAT padding[3];
};
static_assert(GFX_MAXTEXUNITS == 4, "the MSL uniform block has four texture units");
static_assert(sizeof(MtlDrawUniforms) == 320, "unexpected MSL uniform block size");

// ============================================================================
//  State encoding
// ============================================================================

static unsigned int MtlBlendToIndex(GfxBlend e)
{
  switch (e) {
  case GFX_ONE:           return 0;
  case GFX_ZERO:          return 1;
  case GFX_SRC_COLOR:     return 2;
  case GFX_INV_SRC_COLOR: return 3;
  case GFX_DST_COLOR:     return 4;
  case GFX_INV_DST_COLOR: return 5;
  case GFX_SRC_ALPHA:     return 6;
  case GFX_INV_SRC_ALPHA: return 7;
  default:                return 0;
  }
}

static unsigned int MtlCompToIndex(GfxComp e)
{
  switch (e) {
  case GFX_NEVER:         return 0;
  case GFX_LESS:          return 1;
  case GFX_LESS_EQUAL:    return 2;
  case GFX_EQUAL:         return 3;
  case GFX_NOT_EQUAL:     return 4;
  case GFX_GREATER_EQUAL: return 5;
  case GFX_GREATER:       return 6;
  case GFX_ALWAYS:        return 7;
  default:                return 7;
  }
}

static unsigned int MtlCullToIndex(GfxFace e)
{
  if (e == GFX_FRONT) return 1;
  if (e == GFX_BACK)  return 2;
  return 0;
}

static unsigned int MtlPolyToIndex(GfxPolyMode e)
{
  if (e == GFX_LINE)  return 1;
  if (e == GFX_POINT) return 2;
  return 0;
}

MtlRenderState::MtlRenderState()
{
  Reset();
}

void MtlRenderState::Reset()
{
  bDepthTest = false;
  bDepthWrite = false;
  bAlphaTest = false;
  bBlending = false;
  bTextureEnvBlend = false;
  bDepthBias = false;
  bFrontCCW = true;
  eDepthFunc = GFX_LESS;
  eCullFace = GFX_NONE;
  eBlendSrc = GFX_ONE;
  eBlendDst = GFX_ONE;
  ePolyMode = GFX_FILL;
  bWriteR = bWriteG = bWriteB = bWriteA = true;
  for (INDEX i = 0; i < GFX_MAXTEXUNITS; i++) {
    abTexture[i] = (i == 0);
    aiTexModulation[i] = 1;
  }
}

bool MtlRenderState::operator==(const MtlRenderState &o) const
{
  if (bDepthTest != o.bDepthTest || bDepthWrite != o.bDepthWrite
   || bAlphaTest != o.bAlphaTest || bBlending != o.bBlending
   || bTextureEnvBlend != o.bTextureEnvBlend
   || bDepthBias != o.bDepthBias || bFrontCCW != o.bFrontCCW
   || eDepthFunc != o.eDepthFunc || eCullFace != o.eCullFace
   || eBlendSrc != o.eBlendSrc || eBlendDst != o.eBlendDst
   || ePolyMode != o.ePolyMode
   || bWriteR != o.bWriteR || bWriteG != o.bWriteG
   || bWriteB != o.bWriteB || bWriteA != o.bWriteA) return false;
  for (INDEX i = 0; i < GFX_MAXTEXUNITS; i++) {
    if (abTexture[i] != o.abTexture[i]) return false;
    if (aiTexModulation[i] != o.aiTexModulation[i]) return false;
  }
  return true;
}

unsigned long long MtlRenderState::GetKey() const
{
  unsigned long long k = 0;
  k |= (unsigned long long)(bDepthTest  ? 1 : 0) << 0;
  k |= (unsigned long long)(bDepthWrite ? 1 : 0) << 1;
  k |= (unsigned long long)(bAlphaTest  ? 1 : 0) << 2;
  k |= (unsigned long long)(bBlending   ? 1 : 0) << 3;
  k |= (unsigned long long)(bDepthBias  ? 1 : 0) << 4;
  k |= (unsigned long long)(bFrontCCW   ? 1 : 0) << 5;
  k |= (unsigned long long)MtlCompToIndex(eDepthFunc) << 6;
  k |= (unsigned long long)MtlCullToIndex(eCullFace) << 10;
  k |= (unsigned long long)MtlBlendToIndex(eBlendSrc) << 12;
  k |= (unsigned long long)MtlBlendToIndex(eBlendDst) << 15;
  k |= (unsigned long long)MtlPolyToIndex(ePolyMode) << 18;
  k |= (unsigned long long)(bWriteR ? 1 : 0) << 20;
  k |= (unsigned long long)(bWriteG ? 1 : 0) << 21;
  k |= (unsigned long long)(bWriteB ? 1 : 0) << 22;
  k |= (unsigned long long)(bWriteA ? 1 : 0) << 23;
  k |= (unsigned long long)(bTextureEnvBlend ? 1 : 0) << 24;
  return k;
}

unsigned long long MtlSamplerFlags::GetKey() const
{
  unsigned long long k = 0;
  k |= (unsigned long long)(eMagFilter & 1) << 0;
  k |= (unsigned long long)(eMinFilter & 1) << 1;
  k |= (unsigned long long)(eMipFilter & 3) << 2;
  k |= (unsigned long long)(eWrapU & 1) << 4;
  k |= (unsigned long long)(eWrapV & 1) << 5;
  k |= (unsigned long long)(ctAnisotropy & 0xFF) << 6;
  return k;
}

bool MtlSamplerFlags::operator==(const MtlSamplerFlags &o) const
{
  return eMagFilter == o.eMagFilter && eMinFilter == o.eMinFilter
      && eMipFilter == o.eMipFilter && eWrapU == o.eWrapU
      && eWrapV == o.eWrapV && ctAnisotropy == o.ctAnisotropy;
}

// ============================================================================
//  The MSL shader source (compiled at runtime, embedded in the binary)
// ============================================================================

static const char *g_pszMtlShaderSource =
R"MSL(
#include <metal_stdlib>
using namespace metal;

struct MtlVertex
{
    float4 Position;
    float4 Color;
    float4 Normal;
    float4 TexCoord[4];
};

struct MtlDrawUniforms
{
    float4x4 textureMatrices[4];
    float4 constantColor;
    float4 clipPlane;
    float colorScale;
    uint useVertexColor;
    uint clipPlaneEnabled;
    float padding[3];
};

struct MtlVarying
{
    float4 position [[position]];
    float4 color;
    float4 uv0;
    float4 uv1;
    float4 uv2;
    float4 uv3;
    float4 clipPosition;
};

vertex MtlVarying ss_vertex(uint vid [[vertex_id]],
                            device const MtlVertex *vertices [[buffer(0)]],
                            constant float4x4 &mvp [[buffer(1)]])
{
    MtlVertex v = vertices[vid];
    MtlVarying o;
    o.position = mvp * v.Position;
    o.clipPosition = o.position;
    o.color = v.Color;
    o.uv0 = v.TexCoord[0];
    o.uv1 = v.TexCoord[1];
    o.uv2 = v.TexCoord[2];
    o.uv3 = v.TexCoord[3];
    return o;
}

fragment float4 ss_fragment(MtlVarying in [[stage_in]],
                            constant MtlDrawUniforms &u [[buffer(0)]],
                            texture2d<float> t0 [[texture(0)]], sampler s0 [[sampler(0)]],
                            texture2d<float> t1 [[texture(1)]], sampler s1 [[sampler(1)]],
                            texture2d<float> t2 [[texture(2)]], sampler s2 [[sampler(2)]],
                            texture2d<float> t3 [[texture(3)]], sampler s3 [[sampler(3)]])
{
    if (u.clipPlaneEnabled != 0 && dot(u.clipPlane, in.clipPosition) < 0.0)
        discard_fragment();

    float4 uv0 = u.textureMatrices[0] * in.uv0;
    float4 uv1 = u.textureMatrices[1] * in.uv1;
    float4 uv2 = u.textureMatrices[2] * in.uv2;
    float4 uv3 = u.textureMatrices[3] * in.uv3;
    float4 vertexColor = u.useVertexColor != 0 ? in.color : u.constantColor;
    float4 c = t0.sample(s0, uv0.xy / uv0.w) * t1.sample(s1, uv1.xy / uv1.w) *
               t2.sample(s2, uv2.xy / uv2.w) * t3.sample(s3, uv3.xy / uv3.w) *
               vertexColor;
    // GL_RGB_SCALE_EXT scales only RGB; alpha stays unscaled for alpha test/blending.
    c.rgb *= u.colorScale;
    return c;
}

fragment float4 ss_fragment_alpha(MtlVarying in [[stage_in]],
                                  constant MtlDrawUniforms &u [[buffer(0)]],
                                  texture2d<float> t0 [[texture(0)]], sampler s0 [[sampler(0)]],
                                  texture2d<float> t1 [[texture(1)]], sampler s1 [[sampler(1)]],
                                  texture2d<float> t2 [[texture(2)]], sampler s2 [[sampler(2)]],
                                  texture2d<float> t3 [[texture(3)]], sampler s3 [[sampler(3)]])
{
    if (u.clipPlaneEnabled != 0 && dot(u.clipPlane, in.clipPosition) < 0.0)
        discard_fragment();

    float4 uv0 = u.textureMatrices[0] * in.uv0;
    float4 uv1 = u.textureMatrices[1] * in.uv1;
    float4 uv2 = u.textureMatrices[2] * in.uv2;
    float4 uv3 = u.textureMatrices[3] * in.uv3;
    float4 vertexColor = u.useVertexColor != 0 ? in.color : u.constantColor;
    float4 c = t0.sample(s0, uv0.xy / uv0.w) * t1.sample(s1, uv1.xy / uv1.w) *
               t2.sample(s2, uv2.xy / uv2.w) * t3.sample(s3, uv3.xy / uv3.w) *
               vertexColor;
    // GL_RGB_SCALE_EXT scales only RGB; alpha stays unscaled for alpha test/blending.
    c.rgb *= u.colorScale;
    if (c.a < 0.5)
        discard_fragment();
    return c;
}

fragment float4 ss_fragment_envblend(MtlVarying in [[stage_in]],
                                     constant MtlDrawUniforms &u [[buffer(0)]],
                                     texture2d<float> t0 [[texture(0)]], sampler s0 [[sampler(0)]],
                                     texture2d<float> t1 [[texture(1)]], sampler s1 [[sampler(1)]],
                                     texture2d<float> t2 [[texture(2)]], sampler s2 [[sampler(2)]],
                                     texture2d<float> t3 [[texture(3)]], sampler s3 [[sampler(3)]])
{
    if (u.clipPlaneEnabled != 0 && dot(u.clipPlane, in.clipPosition) < 0.0)
        discard_fragment();

    float4 uv0 = u.textureMatrices[0] * in.uv0;
    float4 uv1 = u.textureMatrices[1] * in.uv1;
    float4 uv2 = u.textureMatrices[2] * in.uv2;
    float4 uv3 = u.textureMatrices[3] * in.uv3;
    float4 vertexColor = u.useVertexColor != 0 ? in.color : u.constantColor;
    float4 tex0 = t0.sample(s0, uv0.xy / uv0.w);
    float4 otherTextures = t1.sample(s1, uv1.xy / uv1.w) *
                           t2.sample(s2, uv2.xy / uv2.w) *
                           t3.sample(s3, uv3.xy / uv3.w);

    // GL_TEXTURE_ENV_MODE GL_BLEND with the default (zero) environment color:
    // Cv = Cf * (1 - Ct) for color, Av = Af * At for alpha (At is 1 for RGB textures).
    float4 c = float4(vertexColor.rgb * (1.0 - tex0.rgb) * otherTextures.rgb,
                      vertexColor.a * tex0.a * otherTextures.a);
    c.rgb *= u.colorScale;
    return c;
}

struct MtlClearOut
{
    float4 position [[position]];
};

vertex MtlClearOut ss_clear_vertex(uint vid [[vertex_id]])
{
    float2 uv = float2((float)((vid << 1) & 2), (float)(vid & 2));
    MtlClearOut o;
    o.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

fragment float4 ss_clear_fragment(constant float4 &color [[buffer(0)]])
{
    return color;
}

struct MtlDepthClearOut
{
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};

fragment MtlDepthClearOut ss_depth_clear_fragment(constant float &d [[buffer(0)]])
{
    MtlDepthClearOut o;
    o.color = float4(0.0);
    o.depth = d;
    return o;
}
)MSL";

// ============================================================================
//  Implementation structure (Objective-C objects live only in this file)
// ============================================================================

struct MtlTextureRecord
{
  id<MTLTexture> texture;
  unsigned int width;
  unsigned int height;

  MtlTextureRecord() : texture(nil), width(0), height(0) {}
};

struct MtlBumpBuffer
{
  id<MTLBuffer> buffer;
  size_t capacity;
  size_t offset;

  MtlBumpBuffer() : buffer(nil), capacity(0), offset(0) {}
};

struct MtlImpl
{
  id<MTLDevice> device;
  id<MTLCommandQueue> queue;
  SDL_MetalView sdlView;
  SDL_Window *window;
  CAMetalLayer *layer;

  id<MTLFunction> fnVertex;
  id<MTLFunction> fnFragment;
  id<MTLFunction> fnFragmentAlpha;
  id<MTLFunction> fnFragmentEnvBlend;
  id<MTLFunction> fnClearVertex;
  id<MTLFunction> fnClearFragment;
  id<MTLFunction> fnDepthClearFragment;

  std::unordered_map<unsigned long long, id<MTLRenderPipelineState> > pipelines;
  std::unordered_map<unsigned long long, id<MTLDepthStencilState> > depthStates;
  std::unordered_map<unsigned long long, id<MTLSamplerState> > samplers;

  id<MTLRenderPipelineState> clearColorPipeline;
  id<MTLRenderPipelineState> clearDepthPipeline;

  id<MTLTexture> depthTexture;
  unsigned int depthWidth;
  unsigned int depthHeight;
  bool depthValid;
  id<MTLTexture> whiteTexture;
  id<MTLSamplerState> whiteSampler;
  unsigned int whiteTextureId;

  std::unordered_map<unsigned int, MtlTextureRecord> textures;
  std::vector<MtlTextureRecord> texturesToDelete;
  unsigned int nextTextureId;

  id<CAMetalDrawable> drawable;
  id<MTLCommandBuffer> commandBuffer;
  id<MTLRenderCommandEncoder> encoder;
  bool inFrame;

  MtlBumpBuffer vertexBuffer;
  MtlBumpBuffer indexBuffer;
  std::vector<id<MTLBuffer> > retiredBuffers;

  float viewportX, viewportY, viewportW, viewportH;
  float viewportMinDepth, viewportMaxDepth;
  unsigned int drawableWidth, drawableHeight;

  int reloadTexturesTimer;

  MtlImpl()
  : device(nil), queue(nil), sdlView(NULL), window(NULL), layer(nil),
    fnVertex(nil), fnFragment(nil), fnFragmentAlpha(nil), fnFragmentEnvBlend(nil),
    fnClearVertex(nil), fnClearFragment(nil),
    fnDepthClearFragment(nil), clearColorPipeline(nil), clearDepthPipeline(nil),
    depthTexture(nil), depthWidth(0), depthHeight(0), depthValid(false),
    whiteTexture(nil), whiteSampler(nil),
    whiteTextureId(0), nextTextureId(1),
    drawable(nil), commandBuffer(nil), encoder(nil), inFrame(false),
    viewportX(0), viewportY(0), viewportW(0), viewportH(0),
    viewportMinDepth(0), viewportMaxDepth(1), drawableWidth(0), drawableHeight(0),
    reloadTexturesTimer(0)
  {}
};

// ============================================================================
//  Helpers
// ============================================================================

static MTLBlendFactor MtlToBlendFactor(GfxBlend e)
{
  switch (e) {
  case GFX_ONE:           return MTLBlendFactorOne;
  case GFX_ZERO:          return MTLBlendFactorZero;
  case GFX_SRC_COLOR:     return MTLBlendFactorSourceColor;
  case GFX_INV_SRC_COLOR: return MTLBlendFactorOneMinusSourceColor;
  case GFX_DST_COLOR:     return MTLBlendFactorDestinationColor;
  case GFX_INV_DST_COLOR: return MTLBlendFactorOneMinusDestinationColor;
  case GFX_SRC_ALPHA:     return MTLBlendFactorSourceAlpha;
  case GFX_INV_SRC_ALPHA: return MTLBlendFactorOneMinusSourceAlpha;
  default:                return MTLBlendFactorOne;
  }
}

static MTLCompareFunction MtlToCompareFunction(GfxComp e)
{
  switch (e) {
  case GFX_NEVER:         return MTLCompareFunctionNever;
  case GFX_LESS:          return MTLCompareFunctionLess;
  case GFX_LESS_EQUAL:    return MTLCompareFunctionLessEqual;
  case GFX_EQUAL:         return MTLCompareFunctionEqual;
  case GFX_NOT_EQUAL:     return MTLCompareFunctionNotEqual;
  case GFX_GREATER_EQUAL: return MTLCompareFunctionGreaterEqual;
  case GFX_GREATER:       return MTLCompareFunctionGreater;
  case GFX_ALWAYS:        return MTLCompareFunctionAlways;
  default:                return MTLCompareFunctionAlways;
  }
}

static void MtlFailWithError(const char *pszWhat, NSError *pError)
{
  const char *pszMsg = pError != nil ? [[pError localizedDescription] UTF8String] : "unknown error";
  CPrintF("Metal ERROR: %s: %s\n", pszWhat, pszMsg);
  FatalError("Metal: %s: %s", pszWhat, pszMsg);
}

static id<MTLRenderPipelineState> MtlGetPipeline(MtlImpl *m, const MtlRenderState &st)
{
  const unsigned long long key = st.GetKey();
  std::unordered_map<unsigned long long, id<MTLRenderPipelineState> >::iterator it = m->pipelines.find(key);
  if (it != m->pipelines.end()) return it->second;

  MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
  pd.vertexFunction = m->fnVertex;
  if (st.bTextureEnvBlend) pd.fragmentFunction = m->fnFragmentEnvBlend;
  else pd.fragmentFunction = st.bAlphaTest ? m->fnFragmentAlpha : m->fnFragment;
  pd.rasterSampleCount = 1;
  pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
  pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;

  MTLRenderPipelineColorAttachmentDescriptor *ca = pd.colorAttachments[0];
  MTLColorWriteMask mask = MTLColorWriteMaskNone;
  if (st.bWriteR) mask |= MTLColorWriteMaskRed;
  if (st.bWriteG) mask |= MTLColorWriteMaskGreen;
  if (st.bWriteB) mask |= MTLColorWriteMaskBlue;
  if (st.bWriteA) mask |= MTLColorWriteMaskAlpha;
  ca.writeMask = mask;

  if (st.bBlending) {
    ca.blendingEnabled = YES;
    ca.sourceRGBBlendFactor = MtlToBlendFactor(st.eBlendSrc);
    ca.destinationRGBBlendFactor = MtlToBlendFactor(st.eBlendDst);
    ca.rgbBlendOperation = MTLBlendOperationAdd;
    ca.sourceAlphaBlendFactor = MtlToBlendFactor(st.eBlendSrc);
    ca.destinationAlphaBlendFactor = MtlToBlendFactor(st.eBlendDst);
    ca.alphaBlendOperation = MTLBlendOperationAdd;
  } else {
    ca.blendingEnabled = NO;
  }

  NSError *error = nil;
  id<MTLRenderPipelineState> ps = [m->device newRenderPipelineStateWithDescriptor:pd error:&error];
  if (ps == nil) {
    MtlFailWithError("render pipeline creation failed", error);
    return nil;
  }
  m->pipelines[key] = ps;
  return ps;
}

static id<MTLDepthStencilState> MtlGetDepthState(MtlImpl *m, MTLCompareFunction compare, bool write)
{
  const unsigned long long key = ((unsigned long long)compare << 1) | (write ? 1ULL : 0ULL);
  std::unordered_map<unsigned long long, id<MTLDepthStencilState> >::iterator it = m->depthStates.find(key);
  if (it != m->depthStates.end()) return it->second;

  MTLDepthStencilDescriptor *dd = [[MTLDepthStencilDescriptor alloc] init];
  dd.depthCompareFunction = compare;
  dd.depthWriteEnabled = write;
  id<MTLDepthStencilState> ds = [m->device newDepthStencilStateWithDescriptor:dd];
  if (ds == nil) {
    FatalError("Metal: failed to create depth stencil state");
    return nil;
  }
  m->depthStates[key] = ds;
  return ds;
}

static id<MTLSamplerState> MtlGetSampler(MtlImpl *m, const MtlSamplerFlags &f)
{
  const unsigned long long key = f.GetKey();
  std::unordered_map<unsigned long long, id<MTLSamplerState> >::iterator it = m->samplers.find(key);
  if (it != m->samplers.end()) return it->second;

  MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
  sd.magFilter = f.eMagFilter ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
  sd.minFilter = f.eMinFilter ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
  sd.mipFilter = (f.eMipFilter == 0) ? MTLSamplerMipFilterNotMipmapped
               : (f.eMipFilter == 1 ? MTLSamplerMipFilterNearest : MTLSamplerMipFilterLinear);
  unsigned int aniso = f.ctAnisotropy;
  if (aniso < 1) aniso = 1;
  if (aniso > 16) aniso = 16;
  sd.maxAnisotropy = (NSUInteger)aniso;
  sd.sAddressMode = f.eWrapU ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeRepeat;
  sd.tAddressMode = f.eWrapV ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeRepeat;
  sd.lodMinClamp = 0.0f;
  sd.lodMaxClamp = FLT_MAX;
  sd.normalizedCoordinates = YES;

  id<MTLSamplerState> ss = [m->device newSamplerStateWithDescriptor:sd];
  if (ss == nil) {
    FatalError("Metal: failed to create sampler state");
    return nil;
  }
  m->samplers[key] = ss;
  return ss;
}

static BOOL MtlBumpAlloc(MtlImpl *m, MtlBumpBuffer &b, size_t size, size_t alignment,
                         id<MTLBuffer> *pOutBuffer, size_t *pOutOffset)
{
  size_t aligned = (b.offset + alignment - 1) & ~(alignment - 1);
  if (b.buffer == nil || aligned + size > b.capacity) {
    size_t newCap = aligned + size;
    if (newCap < 8 * 1024 * 1024) newCap = 8 * 1024 * 1024;
    if (newCap < b.capacity * 2) newCap = b.capacity * 2;
    if (b.buffer != nil) m->retiredBuffers.push_back(b.buffer);
    b.buffer = [m->device newBufferWithLength:newCap options:MTLResourceStorageModeShared];
    if (b.buffer == nil) {
      FatalError("Metal: failed to allocate a %zu byte dynamic buffer", newCap);
      return NO;
    }
    b.capacity = newCap;
    b.offset = 0;
    aligned = 0;
  }
  *pOutBuffer = b.buffer;
  *pOutOffset = aligned;
  b.offset = aligned + size;
  return YES;
}

// Make the currently stored viewport/scissor active on the encoder.
static void MtlApplyViewport(MtlImpl *m)
{
  if (m->encoder == nil) return;

  float x = m->viewportX, y = m->viewportY, w = m->viewportW, h = m->viewportH;
  [m->encoder setViewport:(MTLViewport){x, y, w, h, m->viewportMinDepth, m->viewportMaxDepth}];

  // clamp the scissor rectangle to the drawable
  int ix = (int)x, iy = (int)y, iw = (int)w, ih = (int)h;
  if (ix < 0) { iw += ix; ix = 0; }
  if (iy < 0) { ih += iy; iy = 0; }
  if (ix + iw > (int)m->drawableWidth)  iw = (int)m->drawableWidth - ix;
  if (iy + ih > (int)m->drawableHeight) ih = (int)m->drawableHeight - iy;
  if (iw < 0) iw = 0;
  if (ih < 0) ih = 0;
  [m->encoder setScissorRect:(MTLScissorRect){(NSUInteger)ix, (NSUInteger)iy, (NSUInteger)iw, (NSUInteger)ih}];
}

// ============================================================================
//  Adapter enumeration (called from CGfxLibrary::InitAPIs)
// ============================================================================

void Mtl_EnumerateAdapters(void)
{
  if (_pGfx == NULL) return;
  CGfxAPI &api = _pGfx->gl_gaAPI[GAT_MTL];
  api.ga_ctAdapters = 0;
  api.ga_iCurrentAdapter = 0;

  @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (dev == nil) {
      CPrintF("GfxLibrary: Metal device is not available.\n");
      return;
    }

    CDisplayAdapter *pda = &api.ga_adaAdapter[0];
    pda->da_ulFlags = 0;
    pda->da_ctDisplayModes = 0;
    pda->da_iCurrentDisplayMode = -1;
    pda->da_strVendor = "Apple";
    pda->da_strRenderer = [[dev name] UTF8String];
    pda->da_strVersion = "Metal";

    const int dpy = 0;
    const int total = SDL_GetNumDisplayModes(dpy);
    for (int i = 0; i < total; i++) {
      if ((uint32_t)pda->da_ctDisplayModes >= (uint32_t)ARRAYCOUNT(pda->da_admDisplayModes)) break;
      SDL_DisplayMode mode;
      if (SDL_GetDisplayMode(dpy, i, &mode) == 0) {
        const int bpp = (int)SDL_BITSPERPIXEL(mode.format);
        if (bpp < 16) continue;
        DisplayDepth bits = DD_DEFAULT;
        switch (bpp) {
          case 16: bits = DD_16BIT; break;
          case 32: bits = DD_32BIT; break;
          case 24: bits = DD_24BIT; break;
          default: break;
        }
        CDisplayMode &dm = pda->da_admDisplayModes[pda->da_ctDisplayModes];
        dm.dm_pixSizeI = mode.w;
        dm.dm_pixSizeJ = mode.h;
        dm.dm_ddDepth = bits;
        pda->da_ctDisplayModes++;
      }
    }
    api.ga_ctAdapters = 1;
    CPrintF("GfxLibrary: Metal adapter found: %s\n", (const char *)pda->da_strRenderer);
  }
}

// ============================================================================
//  MtlMain
// ============================================================================

MtlMain::MtlMain()
{
  pImpl = new MtlImpl();
  Reset_Metal();
}

MtlMain::~MtlMain()
{
  EndDriver_Metal();
  delete pImpl;
  pImpl = NULL;
}

void MtlMain::Reset_Metal()
{
  gl_MtlState.Reset();
  for (INDEX i = 0; i < GFX_MAXTEXUNITS; i++) {
    gl_MtlActiveTextureIds[i] = 0;
    gl_MtlActiveSamplerFlags[i].eMagFilter = 1;
    gl_MtlActiveSamplerFlags[i].eMinFilter = 1;
    gl_MtlActiveSamplerFlags[i].eMipFilter = 0;
    gl_MtlActiveSamplerFlags[i].eWrapU = 0;
    gl_MtlActiveSamplerFlags[i].eWrapV = 0;
    gl_MtlActiveSamplerFlags[i].ctAnisotropy = 1;
    memset(gl_MtlTextureMatrix[i], 0, sizeof(gl_MtlTextureMatrix[i]));
    gl_MtlTextureMatrix[i][0] = 1.0f;
    gl_MtlTextureMatrix[i][5] = 1.0f;
    gl_MtlTextureMatrix[i][10] = 1.0f;
    gl_MtlTextureMatrix[i][15] = 1.0f;
  }
  gl_MtlConstantColor[0] = gl_MtlConstantColor[1] = gl_MtlConstantColor[2] = gl_MtlConstantColor[3] = 1.0f;
  for (INDEX i = 0; i < 4; i++) gl_MtlClipPlane[i] = 0.0;
  GFX_iActiveTexUnit = 0;
}

BOOL MtlMain::InitDriver_Metal()
{
  MtlImpl *m = pImpl;
  if (m->device != nil) return TRUE;

  @autoreleasepool {
    m->device = MTLCreateSystemDefaultDevice();
    if (m->device == nil) {
      CPrintF("Metal ERROR: MTLCreateSystemDefaultDevice returned nil.\n");
      return FALSE;
    }
    m->queue = [m->device newCommandQueue];
    if (m->queue == nil) {
      CPrintF("Metal ERROR: could not create a command queue.\n");
      return FALSE;
    }

    NSError *error = nil;
    NSString *src = [NSString stringWithUTF8String:g_pszMtlShaderSource];
    id<MTLLibrary> library = [m->device newLibraryWithSource:src options:nil error:&error];
    if (library == nil) {
      MtlFailWithError("shader library compilation failed", error);
      return FALSE;
    }
    m->fnVertex = [library newFunctionWithName:@"ss_vertex"];
    m->fnFragment = [library newFunctionWithName:@"ss_fragment"];
    m->fnFragmentAlpha = [library newFunctionWithName:@"ss_fragment_alpha"];
    m->fnFragmentEnvBlend = [library newFunctionWithName:@"ss_fragment_envblend"];
    m->fnClearVertex = [library newFunctionWithName:@"ss_clear_vertex"];
    m->fnClearFragment = [library newFunctionWithName:@"ss_clear_fragment"];
    m->fnDepthClearFragment = [library newFunctionWithName:@"ss_depth_clear_fragment"];
    if (m->fnVertex == nil || m->fnFragment == nil || m->fnFragmentAlpha == nil
        || m->fnFragmentEnvBlend == nil
        || m->fnClearVertex == nil || m->fnClearFragment == nil || m->fnDepthClearFragment == nil) {
      FatalError("Metal: shader function lookup failed");
      return FALSE;
    }

    // Pipelines used by the clear emulation (no blending, depth semantics are
    // irrelevant for color clear and explicitly controlled for depth clear).
    {
      MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
      pd.vertexFunction = m->fnClearVertex;
      pd.fragmentFunction = m->fnClearFragment;
      pd.rasterSampleCount = 1;
      pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
      pd.colorAttachments[0].writeMask = MTLColorWriteMaskAll;
      pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
      NSError *e = nil;
      m->clearColorPipeline = [m->device newRenderPipelineStateWithDescriptor:pd error:&e];
      if (m->clearColorPipeline == nil) { MtlFailWithError("clear color pipeline creation failed", e); return FALSE; }
    }
    {
      MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
      pd.vertexFunction = m->fnClearVertex;
      pd.fragmentFunction = m->fnDepthClearFragment;
      pd.rasterSampleCount = 1;
      pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
      pd.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
      pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
      NSError *e = nil;
      m->clearDepthPipeline = [m->device newRenderPipelineStateWithDescriptor:pd error:&e];
      if (m->clearDepthPipeline == nil) { MtlFailWithError("clear depth pipeline creation failed", e); return FALSE; }
    }

    CPrintF("Metal: device '%s' initialized, command queue and shaders ready.\n",
      [m->device.name UTF8String]);
  }

  return TRUE;
}

void MtlMain::EndDriver_Metal()
{
  MtlImpl *m = pImpl;
  if (m == NULL) return;

  // make sure no GPU work is still executing
  if (m->commandBuffer != nil) {
    [m->commandBuffer waitUntilCompleted];
  }
  m->encoder = nil;
  m->commandBuffer = nil;
  m->drawable = nil;
  m->inFrame = false;

  DestroyView();

  m->pipelines.clear();
  m->depthStates.clear();
  m->samplers.clear();
  m->clearColorPipeline = nil;
  m->clearDepthPipeline = nil;
  m->textures.clear();
  m->texturesToDelete.clear();
  m->retiredBuffers.clear();
  m->vertexBuffer = MtlBumpBuffer();
  m->indexBuffer = MtlBumpBuffer();
  m->depthTexture = nil;
  m->depthWidth = m->depthHeight = 0;
  m->whiteTexture = nil;
  m->whiteTextureId = 0;
  m->whiteSampler = nil;
  m->fnVertex = nil;
  m->fnFragment = nil;
  m->fnFragmentAlpha = nil;
  m->fnFragmentEnvBlend = nil;
  m->fnClearVertex = nil;
  m->fnClearFragment = nil;
  m->fnDepthClearFragment = nil;
  m->queue = nil;
  m->device = nil;
  m->nextTextureId = 1;
}

void MtlMain::CreateView(SDL_Window *pWindow)
{
  MtlImpl *m = pImpl;
  if (m == NULL) return;
  if (m->sdlView != NULL) DestroyView();

  if (pWindow == NULL) {
    CPrintF("Metal ERROR: CreateView called with a NULL window.\n");
    return;
  }

  m->sdlView = SDL_Metal_CreateView(pWindow);
  if (m->sdlView == NULL) {
    FatalError("Metal: SDL_Metal_CreateView failed: %s", SDL_GetError());
    return;
  }
  m->window = pWindow;
  m->layer = (__bridge CAMetalLayer *)SDL_Metal_GetLayer(m->sdlView);
  if (m->layer == nil) {
    FatalError("Metal: SDL_Metal_GetLayer returned nil");
    return;
  }
  m->layer.device = m->device;
  m->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  m->layer.framebufferOnly = YES;

  int w = 0, h = 0;
  SDL_Metal_GetDrawableSize(pWindow, &w, &h);
  if (w > 0 && h > 0) m->layer.drawableSize = CGSizeMake(w, h);
  CPrintF("Metal: CAMetalLayer created (%dx%d).\n", w, h);
}

void MtlMain::DestroyView()
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->sdlView == NULL) return;

  @autoreleasepool {
    m->encoder = nil;
    m->commandBuffer = nil;
    m->drawable = nil;
    m->inFrame = false;
    m->layer = nil;
    SDL_Metal_DestroyView(m->sdlView);
    m->sdlView = NULL;
    m->window = NULL;
  }
}

void MtlMain::ResizeView()
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->layer == nil || m->window == NULL) return;

  int w = 0, h = 0;
  SDL_Metal_GetDrawableSize(m->window, &w, &h);
  if (w > 0 && h > 0) m->layer.drawableSize = CGSizeMake(w, h);
  m->layer.contentsScale = 1.0;
}

void MtlMain::InitContext_Metal()
{
  // must have context
  ASSERT(_pGfx->gl_pvpActive != NULL);

  // reset engine's internal state variables (same as Vulkan/OpenGL init)
  for (INDEX iUnit = 0; iUnit < GFX_MAXTEXUNITS; iUnit++) {
    GFX_abTexture[iUnit] = FALSE;
    GFX_iTexModulation[iUnit] = 1;
  }
  GFX_iActiveTexUnit = 0;
  _pGfx->gl_ctMaxStreams = 16;

  extern FLOAT GFX_fLastL, GFX_fLastR, GFX_fLastT, GFX_fLastB, GFX_fLastN, GFX_fLastF;
  GFX_fLastL = GFX_fLastR = GFX_fLastT = GFX_fLastB = GFX_fLastN = GFX_fLastF = 0;
  GFX_bViewMatrix = TRUE;
  extern BOOL GFX_bTruform;
  extern BOOL GFX_bClipping;
  extern BOOL GFX_bDithering;
  extern BOOL GFX_bBlending;
  extern BOOL GFX_bDepthTest;
  extern BOOL GFX_bAlphaTest;
  extern BOOL GFX_bClipPlane;
  extern BOOL GFX_bDepthWrite;
  extern BOOL GFX_bColorArray;
  extern GfxBlend GFX_eBlendSrc, GFX_eBlendDst;
  extern GfxComp GFX_eDepthFunc;
  extern GfxFace GFX_eCullFace;
  extern BOOL GFX_bFrontFace;

  GFX_bTruform = FALSE;
  GFX_bClipping = TRUE;
  GFX_abTexture[0] = TRUE;
  GFX_bDithering = TRUE;
  GFX_bBlending = FALSE;
  GFX_bDepthTest = FALSE;
  GFX_bAlphaTest = FALSE;
  GFX_bClipPlane = FALSE;
  GFX_eCullFace = GFX_NONE;
  GFX_bFrontFace = TRUE;
  GFX_bDepthWrite = FALSE;
  GFX_eDepthFunc = GFX_LESS_EQUAL;
  GFX_eBlendSrc = GFX_eBlendDst = GFX_ONE;
  GFX_fMinDepthRange = 0.0f;
  GFX_fMaxDepthRange = 1.0f;
  GFX_bColorArray = FALSE;

  // Reset per-draw state that persists across frames (texture matrices,
  // constant color, clip plane) when the graphics context is (re)created.
  Reset_Metal();
  gl_MtlState.Reset();
  gl_MtlState.eDepthFunc = GFX_LESS_EQUAL;
  gl_MtlState.eBlendSrc = GFX_ONE;
  gl_MtlState.eBlendDst = GFX_ONE;
  gl_MtlState.bFrontCCW = true;

  gl_MtlVerts.New(1024);
  gl_MtlVerts.SetAllocationStep(1024);

  // report header
  CPrintF(TRANS("\n* Metal context created: *------------------------------------\n"));
  CDisplayAdapter &da = _pGfx->gl_gaAPI[GAT_MTL].ga_adaAdapter[_pGfx->gl_iCurrentAdapter];
  CPrintF("  (%s, %s, %s)\n\n", (const char *)da.da_strVendor, (const char *)da.da_strRenderer, (const char *)da.da_strVersion);

  _pGfx->gl_ctTextureUnits = 4;
  _pGfx->gl_ctRealTextureUnits = 4;

  _pGfx->gl_fMaxTextureLODBias = 0.0f;
  _pGfx->gl_iMaxTextureAnisotropy = 16;

  _pGfx->gl_iTessellationLevel = 0;
  _pGfx->gl_iMaxTessellationLevel = 0;

  _pGfx->gl_ulFlags |= GLF_HASACCELERATION;
  _pGfx->gl_ulFlags |= GLF_32BITTEXTURES;
  _pGfx->gl_ulFlags |= GLF_VSYNC;
  _pGfx->gl_ulFlags &= ~GLF_TEXTURECOMPRESSION;
  _pGfx->gl_ulFlags |= GLF_EXT_EDGECLAMP;

  // setup fog and haze textures
  extern PIX _fog_pixSizeH;
  extern PIX _fog_pixSizeL;
  extern PIX _haze_pixSize;
  extern ULONG _fog_ulTexture;
  extern ULONG _haze_ulTexture;
  _fog_ulTexture = CreateTexture();
  _haze_ulTexture = CreateTexture();
  _fog_pixSizeH = 0;
  _fog_pixSizeL = 0;
  _haze_pixSize = 0;

  unsigned int noTexturePixels[4] = { 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF };
  MtlMipLevel noTextureSize = { 1, 1 };
  unsigned int emptyId = CreateTexture();
  InitTexture32Bit(emptyId, noTexturePixels, &noTextureSize, 1, false);
  MtlImpl *m = pImpl;
  m->whiteTextureId = emptyId;
  m->whiteTexture = m->textures[emptyId].texture;
  {
    MtlSamplerFlags whiteFlags;
    whiteFlags.eMagFilter = 1; whiteFlags.eMinFilter = 1; whiteFlags.eMipFilter = 0;
    whiteFlags.eWrapU = 1; whiteFlags.eWrapV = 1; whiteFlags.ctAnisotropy = 1;
    m->whiteSampler = MtlGetSampler(m, whiteFlags);
  }

  // prepare pattern texture
  extern CTexParams _tpPattern;
  extern ULONG _ulPatternTexture;
  extern ULONG _ulLastUploadedPattern;
  _ulPatternTexture = CreateTexture();
  _ulLastUploadedPattern = 0;
  _tpPattern.Clear();

  // reset texture filtering and array locking
  _tpGlobal[0].Clear();
  _tpGlobal[1].Clear();
  _tpGlobal[2].Clear();
  _tpGlobal[3].Clear();
  extern INDEX GFX_ctVertices;
  GFX_ctVertices = 0;
  _pGfx->gl_dwVertexShader = NONE;

  extern INDEX gap_iTextureFiltering;
  extern INDEX gap_iTextureAnisotropy;
  extern void gfxSetTextureFiltering(INDEX &iFilter, INDEX &iAniso);
  gfxSetTextureFiltering(gap_iTextureFiltering, gap_iTextureAnisotropy);

  // mark pretouching and probing
  extern BOOL _bNeedPretouch;
  _bNeedPretouch = TRUE;
  _pGfx->gl_bAllowProbing = FALSE;

  extern void UpdateGfxSysCVars(void);
  UpdateGfxSysCVars();

  extern INDEX shd_bCacheAll;
  extern void ReloadTextures(void);
  extern void CacheShadows(void);
  ReloadTextures();
  if (shd_bCacheAll) CacheShadows();

  m->reloadTexturesTimer = 3;

  CPrintF("Metal: context state initialized (%s).\n", "native Metal renderer");
}

BOOL MtlMain::SetCurrentViewport_Metal(CViewPort *pvp)
{
  CDisplayMode dm;
  _pGfx->GetCurrentDisplayMode(dm);
  ASSERT((dm.dm_pixSizeI == 0 && dm.dm_pixSizeJ == 0) || (dm.dm_pixSizeI != 0 && dm.dm_pixSizeJ != 0));

  int width = 0, height = 0;
  SDL_Metal_GetDrawableSize((SDL_Window *)pvp->vp_hWnd, &width, &height);
  const PIX pixWinSizeI = (PIX)width;
  const PIX pixWinSizeJ = (PIX)height;

  // full screen allows only one window
  if (dm.dm_pixSizeI == pixWinSizeI && dm.dm_pixSizeJ == pixWinSizeJ)
  {
    _pGfx->gl_pvpActive = pvp;
    if (_pGfx->gl_ulFlags & GLF_INITONNEXTWINDOW) InitContext_Metal();
    _pGfx->gl_ulFlags &= ~GLF_INITONNEXTWINDOW;
    return TRUE;
  }

  // if must init entire Metal backend
  if (_pGfx->gl_ulFlags & GLF_INITONNEXTWINDOW) {
    _pGfx->gl_ulFlags &= ~GLF_INITONNEXTWINDOW;
    pvp->CloseCanvas();
    pvp->OpenCanvas();
    _pGfx->gl_pvpActive = pvp;
    InitContext_Metal();
    pvp->vp_ctDisplayChanges = _pGfx->gl_ctDriverChanges;
    return TRUE;
  }

  // if window was not set for this driver
  if (pvp->vp_ctDisplayChanges < _pGfx->gl_ctDriverChanges) {
    pvp->CloseCanvas();
    pvp->OpenCanvas();
    pvp->vp_ctDisplayChanges = _pGfx->gl_ctDriverChanges;
    _pGfx->gl_pvpActive = pvp;
    return TRUE;
  }

  if (_pGfx->gl_pvpActive != NULL && _pGfx->gl_pvpActive->vp_hWnd == pvp->vp_hWnd) return TRUE;

  _pGfx->gl_pvpActive = pvp;
  return TRUE;
}

void MtlMain::SwapBuffers_Metal()
{
  MtlImpl *m = pImpl;
  if (m == NULL) return;

  // The Vulkan port had to re-reload textures during the first frames after
  // context initialization, otherwise some textures were not fully uploaded.
  if (m->reloadTexturesTimer > 0) {
    extern INDEX shd_bCacheAll;
    extern void ReloadTextures(void);
    extern void CacheShadows(void);
    ReloadTextures();
    if (shd_bCacheAll) CacheShadows();
    m->reloadTexturesTimer--;
  }
}

void MtlMain::SetViewport_Metal(float leftUpperX, float leftUpperY, float width, float height, float minDepth, float maxDepth)
{
  MtlImpl *m = pImpl;
  m->viewportX = leftUpperX;
  m->viewportY = leftUpperY;
  m->viewportW = width;
  m->viewportH = height;
  m->viewportMinDepth = minDepth;
  m->viewportMaxDepth = maxDepth;
  MtlApplyViewport(m);
}

void MtlMain::UpdateViewportDepth(float minDepth, float maxDepth)
{
  MtlImpl *m = pImpl;
  m->viewportMinDepth = minDepth;
  m->viewportMaxDepth = maxDepth;
  MtlApplyViewport(m);
}

void MtlMain::StartFrame()
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->device == nil || m->layer == nil) return;
  if (m->inFrame) return;
  if (m->encoder != nil || m->commandBuffer != nil) {
    CPrintF("Metal: StartFrame called with an unfinished previous frame.\n");
    return;
  }

  @autoreleasepool {
    // Reset the per-frame bump allocators. The previous command buffer has
    // been waited for in EndFrame, so this is safe.
    m->vertexBuffer.offset = 0;
    m->indexBuffer.offset = 0;

    int w = 0, h = 0;
    SDL_Metal_GetDrawableSize(m->window, &w, &h);
    if (w <= 0 || h <= 0) {
      CPrintF("Metal: drawable has zero size (%dx%d), skipping frame.\n", w, h);
      return;
    }
    m->layer.drawableSize = CGSizeMake(w, h);

    if (m->depthTexture == nil || (unsigned int)w != m->depthWidth || (unsigned int)h != m->depthHeight) {
      MTLTextureDescriptor *dd = [[MTLTextureDescriptor alloc] init];
      dd.textureType = MTLTextureType2D;
      dd.pixelFormat = MTLPixelFormatDepth32Float;
      dd.width = (NSUInteger)w;
      dd.height = (NSUInteger)h;
      dd.mipmapLevelCount = 1;
      dd.usage = MTLTextureUsageRenderTarget;
      // Shared on Apple Silicon: after EndFrame has waited for the GPU, the
      // lens-flare visibility check reads a few pixels directly on the CPU.
      dd.storageMode = MTLStorageModeShared;
      m->depthTexture = [m->device newTextureWithDescriptor:dd];
      if (m->depthTexture == nil) FatalError("Metal: failed to create a %dx%d depth texture", w, h);
      m->depthWidth = (unsigned int)w;
      m->depthHeight = (unsigned int)h;
      m->depthValid = false;
    }

    id<CAMetalDrawable> dr = [m->layer nextDrawable];
    if (dr == nil) {
      CPrintF("Metal: nextDrawable returned nil, skipping frame.\n");
      return;
    }
    m->drawable = dr;
    m->drawableWidth = (unsigned int)w;
    m->drawableHeight = (unsigned int)h;

    m->commandBuffer = [m->queue commandBuffer];
    m->commandBuffer.label = @"SeriousSam Metal frame";

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = dr.texture;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.25, 0.25, 0.25, 1.0);
    rpd.depthAttachment.texture = m->depthTexture;
    rpd.depthAttachment.loadAction = MTLLoadActionClear;
    rpd.depthAttachment.storeAction = MTLStoreActionStore;
    rpd.depthAttachment.clearDepth = 0.0;

    m->encoder = [m->commandBuffer renderCommandEncoderWithDescriptor:rpd];
    if (m->encoder == nil) FatalError("Metal: failed to create a render command encoder");

    m->inFrame = true;

    // start with the whole drawable as viewport
    m->viewportX = 0; m->viewportY = 0;
    m->viewportW = (float)w; m->viewportH = (float)h;
    m->viewportMinDepth = 0.0f; m->viewportMaxDepth = 1.0f;
    MtlApplyViewport(m);
  }
}

void MtlMain::EndFrame()
{
  MtlImpl *m = pImpl;
  if (m == NULL || !m->inFrame) return;

  @autoreleasepool {
    [m->encoder endEncoding];
    m->encoder = nil;

    if (m->drawable != nil) {
      [m->commandBuffer presentDrawable:m->drawable];
    }
    [m->commandBuffer commit];
    [m->commandBuffer waitUntilCompleted];

    NSError *error = m->commandBuffer.error;
    if (error != nil) {
      m->commandBuffer = nil;
      m->drawable = nil;
      m->inFrame = false;
      MtlFailWithError("GPU command buffer failed", error);
    }

    m->commandBuffer = nil;
    m->drawable = nil;
    m->inFrame = false;
    m->depthValid = true;

    m->retiredBuffers.clear();
    m->texturesToDelete.clear();
  }
}

BOOL MtlMain::GetDepthPixel(int iX, int iY, FLOAT &fDepth)
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->depthTexture == nil || !m->depthValid) return FALSE;
  if (iX < 0 || iY < 0) return FALSE;
  if ((unsigned int)iX >= m->depthWidth || (unsigned int)iY >= m->depthHeight) return FALSE;

  float f = 1.0f;
  [m->depthTexture getBytes:&f
                bytesPerRow:sizeof(float)
                 fromRegion:MTLRegionMake2D((NSUInteger)iX, (NSUInteger)iY, 1, 1)
                mipmapLevel:0];
  fDepth = f;
  return TRUE;
}

void MtlMain::WaitForGPU()
{
  MtlImpl *m = pImpl;
  if (m == NULL) return;
  if (m->commandBuffer != nil) {
    [m->commandBuffer waitUntilCompleted];
  }
}

// ============================================================================
//  Textures
// ============================================================================

unsigned int MtlMain::CreateTexture()
{
  return CreateTexture(pImpl->nextTextureId++);
}

unsigned int MtlMain::CreateTexture(unsigned int textureId)
{
  pImpl->textures[textureId] = MtlTextureRecord();
  return textureId;
}

void MtlMain::SetTexture(unsigned int textureUnit, unsigned int textureId, const MtlSamplerFlags &flags)
{
  if (textureUnit >= GFX_MAXTEXUNITS) return;
  std::unordered_map<unsigned int, MtlTextureRecord>::iterator it = pImpl->textures.find(textureId);
  if (it == pImpl->textures.end()) return;
  gl_MtlActiveTextureIds[textureUnit] = textureId;
  gl_MtlActiveSamplerFlags[textureUnit] = flags;
}

void MtlMain::InitTexture32Bit(unsigned int &textureId, void *textureData,
                               MtlMipLevel *mipLevels, unsigned int mipLevelsCount, bool onlyUpdate)
{
  MtlImpl *m = pImpl;
  if (mipLevelsCount == 0) return;

  std::unordered_map<unsigned int, MtlTextureRecord>::iterator it = m->textures.find(textureId);
  if (it == m->textures.end()) {
    it = m->textures.insert(std::make_pair(textureId, MtlTextureRecord())).first;
  }
  MtlTextureRecord &rec = it->second;

  if (!onlyUpdate && rec.texture != nil) onlyUpdate = true;
  if (onlyUpdate && (mipLevels[0].width != rec.width || mipLevels[0].height != rec.height)) {
    m->texturesToDelete.push_back(rec);
    m->textures.erase(it);
    it = m->textures.insert(std::make_pair(textureId, MtlTextureRecord())).first;
    onlyUpdate = false;
  }

  if (rec.texture == nil) {
    MTLTextureDescriptor *td = [[MTLTextureDescriptor alloc] init];
    td.textureType = MTLTextureType2D;
    td.pixelFormat = MTLPixelFormatRGBA8Unorm;
    td.width = mipLevels[0].width;
    td.height = mipLevels[0].height;
    td.mipmapLevelCount = mipLevelsCount;
    td.usage = MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;
    rec.texture = [m->device newTextureWithDescriptor:td];
    if (rec.texture == nil) {
      FatalError("Metal: failed to allocate texture %ux%u (%u mips)", mipLevels[0].width, mipLevels[0].height, mipLevelsCount);
      return;
    }
  }

  rec.width = mipLevels[0].width;
  rec.height = mipLevels[0].height;

  size_t offset = 0;
  for (unsigned int i = 0; i < mipLevelsCount; i++) {
    const unsigned int w = mipLevels[i].width;
    const unsigned int h = mipLevels[i].height;
    if (w == 0 || h == 0) break;
    [rec.texture replaceRegion:MTLRegionMake2D(0, 0, w, h)
                   mipmapLevel:i
                     withBytes:(const unsigned char *)textureData + offset
                   bytesPerRow:w * 4];
    offset += (size_t)w * h * 4;
  }
}

void MtlMain::AddTextureToDeletion(unsigned int textureId)
{
  MtlImpl *m = pImpl;
  if (textureId == m->whiteTextureId) return;
  std::unordered_map<unsigned int, MtlTextureRecord>::iterator it = m->textures.find(textureId);
  if (it == m->textures.end()) return;
  m->texturesToDelete.push_back(it->second);
  m->textures.erase(it);
}

unsigned int MtlMain::GetTexturePixCount(unsigned int textureId)
{
  std::unordered_map<unsigned int, MtlTextureRecord>::iterator it = pImpl->textures.find(textureId);
  if (it == pImpl->textures.end()) return 0;
  return it->second.width * it->second.height;
}

// ============================================================================
//  Drawing
// ============================================================================

static void MtlMultiplyMatrices(FLOAT *result, const FLOAT *a, const FLOAT *b)
{
  FLOAT tmp[16];
  for (int i = 0; i < 4; i++) {
    for (int j = 0; j < 4; j++) {
      tmp[i * 4 + j] =
        a[i * 4 + 0] * b[0 * 4 + j] +
        a[i * 4 + 1] * b[1 * 4 + j] +
        a[i * 4 + 2] * b[2 * 4 + j] +
        a[i * 4 + 3] * b[3 * 4 + j];
    }
  }
  memcpy(result, tmp, sizeof(tmp));
}

// Invert a column-major 4x4 matrix, used to move the user clip plane from
// eye space (OpenGL's glClipPlane convention) into clip space.
static bool MtlInvertMatrix(const FLOAT *m, FLOAT *out)
{
  double a[4][8];
  for (int r = 0; r < 4; r++) {
    for (int c = 0; c < 4; c++) {
      a[r][c] = m[c * 4 + r];
      a[r][c + 4] = (r == c) ? 1.0 : 0.0;
    }
  }

  for (int col = 0; col < 4; col++) {
    int pivot = col;
    for (int r = col + 1; r < 4; r++) {
      if (fabs(a[r][col]) > fabs(a[pivot][col])) pivot = r;
    }
    if (fabs(a[pivot][col]) < 1e-20) return false;
    if (pivot != col) {
      for (int c = 0; c < 8; c++) {
        double t = a[col][c];
        a[col][c] = a[pivot][c];
        a[pivot][c] = t;
      }
    }
    const double scale = a[col][col];
    for (int c = 0; c < 8; c++) a[col][c] /= scale;
    for (int r = 0; r < 4; r++) {
      if (r == col) continue;
      const double factor = a[r][col];
      for (int c = 0; c < 8; c++) a[r][c] -= factor * a[col][c];
    }
  }

  for (int r = 0; r < 4; r++) {
    for (int c = 0; c < 4; c++) out[c * 4 + r] = (FLOAT)a[r][c + 4];
  }
  return true;
}

void MtlMain::DrawTriangles(unsigned int indexCount, const unsigned int *indices)
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->encoder == nil) return;
  if (indexCount == 0 || indices == NULL) return;

  CStaticStackArray<MtlVertex> &verts = gl_MtlVerts;
  if (verts.Count() <= 0) return;

  const size_t vertexCount = (size_t)verts.Count();
  const size_t vertexBytes = vertexCount * sizeof(MtlVertex);
  const size_t indexBytes = (size_t)indexCount * sizeof(unsigned int);

  id<MTLBuffer> vb = nil, ib = nil;
  size_t vbOffset = 0, ibOffset = 0;

  // Wireframe: expand each triangle to three independent lines. The engine's
  // GFX_LINE polygon mode is used only for a few debug/editor paths, so a
  // simple expansion is sufficient for the prototype.
  std::vector<unsigned int> expandedIndices;
  const unsigned int *pIndexData = indices;
  unsigned int drawIndexCount = indexCount;
  MTLPrimitiveType primitive = MTLPrimitiveTypeTriangle;
  if (gl_MtlState.ePolyMode == GFX_LINE) {
    expandedIndices.reserve(indexCount * 2);
    for (unsigned int i = 0; i + 2 < indexCount; i += 3) {
      expandedIndices.push_back(indices[i + 0]); expandedIndices.push_back(indices[i + 1]);
      expandedIndices.push_back(indices[i + 1]); expandedIndices.push_back(indices[i + 2]);
      expandedIndices.push_back(indices[i + 2]); expandedIndices.push_back(indices[i + 0]);
    }
    pIndexData = expandedIndices.empty() ? NULL : &expandedIndices[0];
    drawIndexCount = (unsigned int)expandedIndices.size();
    primitive = MTLPrimitiveTypeLine;
  }

  if (!MtlBumpAlloc(m, m->vertexBuffer, vertexBytes, 256, &vb, &vbOffset)) return;
  if (!MtlBumpAlloc(m, m->indexBuffer, (size_t)drawIndexCount * sizeof(unsigned int), 256, &ib, &ibOffset)) return;

  memcpy((unsigned char *)vb.contents + vbOffset, &verts[0], vertexBytes);
  memcpy((unsigned char *)ib.contents + ibOffset, pIndexData, (size_t)drawIndexCount * sizeof(unsigned int));

  const MtlRenderState &st = gl_MtlState;
  id<MTLRenderPipelineState> ps = MtlGetPipeline(m, st);
  [m->encoder setRenderPipelineState:ps];

  MTLCompareFunction cmp = st.bDepthTest ? MtlToCompareFunction(st.eDepthFunc) : MTLCompareFunctionAlways;
  bool depthWrite = st.bDepthWrite;
  [m->encoder setDepthStencilState:MtlGetDepthState(m, cmp, depthWrite)];

  if (st.eCullFace == GFX_FRONT) [m->encoder setCullMode:MTLCullModeFront];
  else if (st.eCullFace == GFX_BACK) [m->encoder setCullMode:MTLCullModeBack];
  else [m->encoder setCullMode:MTLCullModeNone];
  [m->encoder setFrontFacingWinding:(st.bFrontCCW ? MTLWindingCounterClockwise : MTLWindingClockwise)];

  if (st.bDepthBias) [m->encoder setDepthBias:-2.0f slopeScale:-1.0f clamp:0.0f];
  else [m->encoder setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];

  float mvp[16];
  if (GFX_bViewMatrix) MtlMultiplyMatrices(mvp, MtlViewMatrix, MtlProjectionMatrix);
  else memcpy(mvp, MtlProjectionMatrix, sizeof(mvp));
  [m->encoder setVertexBytes:mvp length:sizeof(mvp) atIndex:1];
  [m->encoder setVertexBuffer:vb offset:vbOffset atIndex:0];

  float textureColorScale = 1.0f;
  for (unsigned int i = 0; i < (unsigned int)GFX_MAXTEXUNITS; i++) {
    id<MTLTexture> texture = m->whiteTexture;
    MtlSamplerFlags flags = gl_MtlActiveSamplerFlags[i];
    flags.eMagFilter = 1; flags.eMinFilter = 1; flags.eMipFilter = 0;
    flags.eWrapU = 1; flags.eWrapV = 1; flags.ctAnisotropy = 1;
    id<MTLSamplerState> sampler = m->whiteSampler;

    if (GFX_abTexture[i]) {
      const unsigned int id = gl_MtlActiveTextureIds[i];
      std::unordered_map<unsigned int, MtlTextureRecord>::iterator it = m->textures.find(id);
      if (it != m->textures.end() && it->second.texture != nil) {
        texture = it->second.texture;
        flags = gl_MtlActiveSamplerFlags[i];
        sampler = MtlGetSampler(m, flags);
        textureColorScale *= (float)GFX_iTexModulation[i];
      }
    }
    [m->encoder setFragmentTexture:texture atIndex:i];
    [m->encoder setFragmentSamplerState:sampler atIndex:i];
  }

  MtlDrawUniforms u;
  memset(&u, 0, sizeof(u));
  memcpy(u.textureMatrices, gl_MtlTextureMatrix, sizeof(u.textureMatrices));
  memcpy(u.constantColor, gl_MtlConstantColor, sizeof(u.constantColor));
  u.colorScale = textureColorScale;
  u.useVertexColor = GFX_bColorArray ? 1u : 0u;
  if (GFX_bClipPlane) {
    FLOAT invProjection[16];
    if (MtlInvertMatrix(MtlProjectionMatrix, invProjection)) {
      // p_clip = transpose(inverse(P)) * p_eye.
      for (int j = 0; j < 4; j++) {
        u.clipPlane[j] = (FLOAT)(
          invProjection[j * 4 + 0] * gl_MtlClipPlane[0] +
          invProjection[j * 4 + 1] * gl_MtlClipPlane[1] +
          invProjection[j * 4 + 2] * gl_MtlClipPlane[2] +
          invProjection[j * 4 + 3] * gl_MtlClipPlane[3]);
      }
      u.clipPlaneEnabled = 1u;
    }
  }
  [m->encoder setFragmentBytes:&u length:sizeof(u) atIndex:0];
  [m->encoder drawIndexedPrimitives:primitive
                        indexCount:(NSUInteger)drawIndexCount
                         indexType:MTLIndexTypeUInt32
                       indexBuffer:ib
                 indexBufferOffset:ibOffset];
}

// ============================================================================
//  Clear emulation (the engine calls these mid-frame, so they are done with a
//  fullscreen triangle restricted by the current viewport/scissor).
// ============================================================================

void MtlMain::ClearColor(const float rgba[4])
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->encoder == nil) return;

  [m->encoder setRenderPipelineState:m->clearColorPipeline];
  [m->encoder setDepthStencilState:MtlGetDepthState(m, MTLCompareFunctionAlways, false)];
  [m->encoder setCullMode:MTLCullModeNone];
  [m->encoder setFrontFacingWinding:MTLWindingCounterClockwise];
  [m->encoder setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];
  float color[4] = { rgba[0], rgba[1], rgba[2], rgba[3] };
  [m->encoder setFragmentBytes:color length:sizeof(color) atIndex:0];
  [m->encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

void MtlMain::ClearDepthRect(int x, int y, int width, int height, float depth)
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->encoder == nil) return;
  if (width <= 0 || height <= 0) return;

  // The coordinates are relative to the current drawport viewport.
  int sx = (int)m->viewportX + x;
  int sy = (int)m->viewportY + y;
  if (sx < 0) { width += sx; sx = 0; }
  if (sy < 0) { height += sy; sy = 0; }
  if (sx + width > (int)m->drawableWidth)  width = (int)m->drawableWidth - sx;
  if (sy + height > (int)m->drawableHeight) height = (int)m->drawableHeight - sy;
  if (width <= 0 || height <= 0) return;

  // Intersect with the current scissor (which equals the locked drawport).
  int cx = (int)m->viewportX, cy = (int)m->viewportY;
  int cw = (int)m->viewportW, ch = (int)m->viewportH;
  int x0 = sx > cx ? sx : cx;
  int y0 = sy > cy ? sy : cy;
  int x1 = (sx + width) < (cx + cw) ? (sx + width) : (cx + cw);
  int y1 = (sy + height) < (cy + ch) ? (sy + height) : (cy + ch);
  if (x1 <= x0 || y1 <= y0) return;

  [m->encoder setScissorRect:(MTLScissorRect){(NSUInteger)x0, (NSUInteger)y0, (NSUInteger)(x1 - x0), (NSUInteger)(y1 - y0)}];
  [m->encoder setRenderPipelineState:m->clearDepthPipeline];
  [m->encoder setDepthStencilState:MtlGetDepthState(m, MTLCompareFunctionAlways, true)];
  [m->encoder setCullMode:MTLCullModeNone];
  [m->encoder setFrontFacingWinding:MTLWindingCounterClockwise];
  [m->encoder setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];
  float depthValue = depth;
  [m->encoder setFragmentBytes:&depthValue length:sizeof(depthValue) atIndex:0];
  [m->encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  // restore the drawport scissor
  MtlApplyViewport(m);
}

void MtlMain::ClearDepth(float depth)
{
  MtlImpl *m = pImpl;
  if (m == NULL || m->encoder == nil) return;

  [m->encoder setRenderPipelineState:m->clearDepthPipeline];
  [m->encoder setDepthStencilState:MtlGetDepthState(m, MTLCompareFunctionAlways, true)];
  [m->encoder setCullMode:MTLCullModeNone];
  [m->encoder setFrontFacingWinding:MTLWindingCounterClockwise];
  [m->encoder setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];
  float depthValue = depth;
  [m->encoder setFragmentBytes:&depthValue length:sizeof(depthValue) atIndex:0];
  [m->encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

#endif // SE1_METAL
