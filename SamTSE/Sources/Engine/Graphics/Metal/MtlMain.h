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

#ifndef SE_INCL_MTLMAIN_H
#define SE_INCL_MTLMAIN_H
#ifdef PRAGMA_ONCE
#pragma once
#endif

#ifdef SE1_METAL

#include <Engine/Base/Timer.h>
#include <Engine/Base/CTString.h>
#include <Engine/Base/Lists.h>
#include <Engine/Math/Functions.h>
#include <Engine/Graphics/Adapter.h>
#include <Engine/Graphics/Color.h>
#include <Engine/Graphics/Vertex.h>
#include <Engine/Graphics/GfxLibrary.h>
#include <Engine/Templates/StaticStackArray.cpp>

struct SDL_Window;
struct MtlImpl;

// Pixel format token that the engine stores in CTextureData::td_ulInternalFormat.
// All engine texture formats are expanded to RGBA8 by the Metal uploader.
#define MTL_TEXFMT_RGBA8 70

// One mip level of an uploaded texture.
struct MtlMipLevel
{
  unsigned int width;
  unsigned int height;
};

// A decoded texture sampler description. The renderer maps every engine
// filter/wrap combination to a cached MTLSamplerState.
struct MtlSamplerFlags
{
  unsigned char eMagFilter;   // 0 = nearest, 1 = linear
  unsigned char eMinFilter;   // 0 = nearest, 1 = linear
  unsigned char eMipFilter;   // 0 = none, 1 = nearest, 2 = linear
  unsigned char eWrapU;       // 0 = repeat, 1 = clamp to edge
  unsigned char eWrapV;       // 0 = repeat, 1 = clamp to edge
  unsigned char ctAnisotropy; // 1, 2, 4, 8, 16

  unsigned long long GetKey() const;
  bool operator==(const MtlSamplerFlags &o) const;
};

// Complete fixed function state that is baked into an MTLRenderPipelineState.
struct MtlRenderState
{
  bool bDepthTest;
  bool bDepthWrite;
  bool bAlphaTest;
  bool bBlending;
  bool bTextureEnvBlend;
  bool bDepthBias;
  bool bFrontCCW;
  GfxComp eDepthFunc;
  GfxFace eCullFace;
  GfxBlend eBlendSrc;
  GfxBlend eBlendDst;
  GfxPolyMode ePolyMode;
  bool bWriteR, bWriteG, bWriteB, bWriteA;
  bool abTexture[GFX_MAXTEXUNITS];
  INDEX aiTexModulation[GFX_MAXTEXUNITS];

  MtlRenderState();
  void Reset();
  bool operator==(const MtlRenderState &o) const;
  unsigned long long GetKey() const;
};

// Vertex layout used by the Metal shaders. It intentionally matches the
// layout that the Vulkan port used so that the same wrapper functions can be
// shared by both backends.
struct MtlVertex
{
  FLOAT Position[4];
  FLOAT Color[4];
  FLOAT Normal[4];
  // Four coordinates per texture unit (s, t, r, q).  The engine uses the
  // fourth component for projective texture mapping and the texture matrix
  // needs all four when it is applied.
  FLOAT TexCoord[16];

  MtlVertex()
  {
    Position[0] = Position[1] = Position[2] = 0.0f;
    Position[3] = 1.0f;
    Color[0] = Color[1] = Color[2] = Color[3] = 1.0f;
    Normal[0] = Normal[2] = Normal[3] = 0.0f;
    Normal[1] = 1.0f;
    for (int i = 0; i < 4; i++)
    {
      TexCoord[i*4 + 0] = 0.0f;
      TexCoord[i*4 + 1] = 0.0f;
      TexCoord[i*4 + 2] = 0.0f;
      TexCoord[i*4 + 3] = 1.0f;
    }
  }

  inline void SetPosition(FLOAT px, FLOAT py, FLOAT pz)
  {
    Position[0] = px; Position[1] = py; Position[2] = pz;
  }
  inline void SetNormal(FLOAT nx, FLOAT ny, FLOAT nz)
  {
    Normal[0] = nx; Normal[1] = ny; Normal[2] = nz;
  }
  inline void SetColorRGBA(FLOAT r, FLOAT g, FLOAT b, FLOAT a = 1.0f)
  {
    Color[0] = r; Color[1] = g; Color[2] = b; Color[3] = a;
  }
  inline void SetTexCoord(INDEX tIndex, FLOAT tx, FLOAT ty)
  {
    TexCoord[tIndex*4 + 0] = tx;
    TexCoord[tIndex*4 + 1] = ty;
    TexCoord[tIndex*4 + 2] = 0.0f;
    TexCoord[tIndex*4 + 3] = 1.0f;
  }
  inline void SetTexCoord4(INDEX tIndex, FLOAT ts, FLOAT tt, FLOAT tr, FLOAT tq)
  {
    TexCoord[tIndex*4 + 0] = ts;
    TexCoord[tIndex*4 + 1] = tt;
    TexCoord[tIndex*4 + 2] = tr;
    TexCoord[tIndex*4 + 3] = tq;
  }
};
#define MTL_VERT_SIZE (sizeof(MtlVertex))

class MtlMain
{
public:
  MtlRenderState gl_MtlState;
  CStaticStackArray<MtlVertex> gl_MtlVerts;
  FLOAT gl_MtlTextureMatrix[GFX_MAXTEXUNITS][16];
  FLOAT gl_MtlConstantColor[4];
  DOUBLE gl_MtlClipPlane[4];

  // per texture unit bindings (valid after SetTexture)
  unsigned int gl_MtlActiveTextureIds[GFX_MAXTEXUNITS];
  MtlSamplerFlags gl_MtlActiveSamplerFlags[GFX_MAXTEXUNITS];

public:
  MtlMain();
  ~MtlMain();

  // lifecycle (called from CGfxLibrary)
  BOOL InitDriver_Metal();
  void EndDriver_Metal();
  void Reset_Metal();
  void InitContext_Metal();
  BOOL SetCurrentViewport_Metal(CViewPort *pvp);
  void SwapBuffers_Metal();
  void SetViewport_Metal(float leftUpperX, float leftUpperY, float width, float height, float minDepth, float maxDepth);
  void UpdateViewportDepth(float minDepth, float maxDepth);

  // SDL view / CAMetalLayer management
  void CreateView(SDL_Window *pWindow);
  void DestroyView();
  void ResizeView();

  // frame
  void StartFrame();
  void EndFrame();
  void WaitForGPU();
  void DrawTriangles(unsigned int indexCount, const unsigned int *indices);

  // Read one pixel from the previous completed frame's depth buffer (used by
  // the lens-flare visibility check). Returns FALSE if readback is unavailable.
  BOOL GetDepthPixel(int iX, int iY, FLOAT &fDepth);

  // textures
  void SetTexture(unsigned int textureUnit, unsigned int textureId, const MtlSamplerFlags &flags);
  unsigned int CreateTexture();
  unsigned int CreateTexture(unsigned int textureId);
  void InitTexture32Bit(unsigned int &textureId, void *textureData,
    MtlMipLevel *mipLevels, unsigned int mipLevelsCount, bool onlyUpdate);
  void AddTextureToDeletion(unsigned int textureId);
  unsigned int GetTexturePixCount(unsigned int textureId);

  // clear helpers
  void ClearColor(const float rgba[4]);
  void ClearDepth(float depth);
  void ClearDepthRect(int x, int y, int width, int height, float depth);

private:
  MtlImpl *pImpl;
};

// Fills _pGfx->gl_gaAPI[GAT_MTL] with the default Metal adapter and SDL modes.
extern void Mtl_EnumerateAdapters(void);

#endif // SE1_METAL
#endif // SE_INCL_MTLMAIN_H
