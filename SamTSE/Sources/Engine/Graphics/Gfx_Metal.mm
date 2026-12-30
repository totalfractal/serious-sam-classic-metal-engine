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

#include <Engine/StdH.h>

#ifdef SE1_METAL

#include <Engine/Graphics/GfxLibrary.h>
#include <Engine/Graphics/Metal/MtlMain.h>
#include <Engine/Graphics/ViewPort.h>
#include <Engine/Base/Statistics_Internal.h>
#include <Engine/Graphics/GfxProfile.h>
#include <Engine/Graphics/Texture.h>
#include <Engine/Math/Functions.h>
#include <Engine/Base/Console.h>

extern INDEX GFX_iActiveTexUnit;

FLOAT MtlProjectionMatrix[16];
FLOAT MtlViewMatrix[16];

// ============================================================================
//  Matrix helpers.  The engine uses OpenGL conventions: column-major storage
//  and the projection matrix from glOrtho()/glFrustum().  Metal's clip space
//  has the same Y direction as OpenGL, but its Z range is [0,1] instead of
//  [-1,1].  We therefore build the usual GL matrix and remap
//  z' = 0.5*z + 0.5*w.
// ============================================================================

void Mtl_MatCopy(float *dest, const float *src)
{
  memcpy(dest, src, 16 * sizeof(float));
}

void Mtl_MatSetIdentity(float *result)
{
  memset(result, 0, 16 * sizeof(float));
  result[0] = result[5] = result[10] = result[15] = 1.0f;
}

void Mtl_MatMultiply(float *result, const float *a, const float *b)
{
  float tmp[16];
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

// Remap the clip-space Z coordinate from GL [-1,1] to Metal [0,1].
static void Mtl_MatRemapDepth(float *m)
{
  // Matrices are stored column-major: element (row, column) is at column*4+row.
  // Replace clip-space row 2 with 0.5*row2 + 0.5*row3 (z' = 0.5*z + 0.5*w).
  for (int col = 0; col < 4; col++) {
    m[col * 4 + 2] = 0.5f * m[col * 4 + 2] + 0.5f * m[col * 4 + 3];
  }
}

// Same parameters as glOrtho(left, right, bottom, top, near, far).
void Mtl_MatOrtho(float *result, float fLeft, float fRight, float fBottom, float fTop, float fNear, float fFar)
{
  const float fRmL = fRight - fLeft;
  const float fTmB = fTop - fBottom;
  const float fFmN = fFar - fNear;

  memset(result, 0, 16 * sizeof(float));
  result[0 * 4 + 0] = 2.0f / fRmL;
  result[1 * 4 + 1] = 2.0f / fTmB;
  result[2 * 4 + 2] = -2.0f / fFmN;
  result[3 * 4 + 0] = -(fRight + fLeft) / fRmL;
  result[3 * 4 + 1] = -(fTop + fBottom) / fTmB;
  result[3 * 4 + 2] = -(fFar + fNear) / fFmN;
  result[3 * 4 + 3] = 1.0f;

  Mtl_MatRemapDepth(result);
}

// Same parameters as glFrustum(left, right, bottom, top, near, far).
void Mtl_MatFrustum(float *result, float fLeft, float fRight, float fBottom, float fTop, float fNear, float fFar)
{
  const float fRmL = fRight - fLeft;
  const float fTmB = fTop - fBottom;
  const float fFmN = fFar - fNear;

  memset(result, 0, 16 * sizeof(float));
  result[0 * 4 + 0] = 2.0f * fNear / fRmL;
  result[1 * 4 + 1] = 2.0f * fNear / fTmB;
  result[2 * 4 + 0] = (fRight + fLeft) / fRmL;
  result[2 * 4 + 1] = (fTop + fBottom) / fTmB;
  result[2 * 4 + 2] = -(fFar + fNear) / fFmN;
  result[2 * 4 + 3] = -1.0f;
  result[3 * 4 + 2] = -(2.0f * fFar * fNear) / fFmN;

  Mtl_MatRemapDepth(result);
}

// ============================================================================
//  CGfxLibrary Metal methods
// ============================================================================

BOOL CGfxLibrary::InitDriver_Metal()
{
  ASSERT(gl_MtlMain == nullptr);
  gl_MtlMain = new MtlMain();
  CPrintF("Metal: new MtlMain...\n");
  if (!gl_MtlMain->InitDriver_Metal()) {
    delete gl_MtlMain;
    gl_MtlMain = nullptr;
    return FALSE;
  }
  return TRUE;
}

void CGfxLibrary::EndDriver_Metal(void)
{
  ASSERT(gl_MtlMain != nullptr);
  gl_MtlMain->EndDriver_Metal();
  delete gl_MtlMain;
  gl_MtlMain = nullptr;
}

void CGfxLibrary::Reset_Metal()
{
  gl_MtlMain->Reset_Metal();
}

void CGfxLibrary::InitContext_Metal()
{
  gl_MtlMain->InitContext_Metal();
}

BOOL CGfxLibrary::SetCurrentViewport_Metal(CViewPort *pvp)
{
  return gl_MtlMain->SetCurrentViewport_Metal(pvp);
}

void CGfxLibrary::SwapBuffers_Metal()
{
  gl_MtlMain->SwapBuffers_Metal();
}

void CGfxLibrary::SetViewport_Metal(float leftUpperX, float leftUpperY, float width, float height, float minDepth, float maxDepth)
{
  gl_MtlMain->SetViewport_Metal(leftUpperX, leftUpperY, width, height, minDepth, maxDepth);
}

// ============================================================================
//  Texture upload helpers (called from Gfx_wrapper.cpp)
// ============================================================================

MtlSamplerFlags UnpackFilter_Metal(INDEX iFilter)
{
  MtlSamplerFlags f;
  f.eMagFilter = 1; f.eMinFilter = 1; f.eMipFilter = 2;
  f.eWrapU = 0; f.eWrapV = 0; f.ctAnisotropy = 1;

  switch (iFilter)
  {
  case 110: case 10:
  case 111: case 11:
    f.eMagFilter = 0; f.eMinFilter = 0; f.eMipFilter = 1; break;
  case 112: case 12:
    f.eMagFilter = 0; f.eMinFilter = 0; f.eMipFilter = 2; break;
  case 220: case 20:
  case 221: case 21:
    f.eMagFilter = 1; f.eMinFilter = 1; f.eMipFilter = 1; break;
  case 222: case 22:
    f.eMagFilter = 1; f.eMinFilter = 1; f.eMipFilter = 2; break;
  case 120: case 121:
    f.eMagFilter = 0; f.eMinFilter = 1; f.eMipFilter = 1; break;
  case 122:
    f.eMagFilter = 0; f.eMinFilter = 1; f.eMipFilter = 2; break;
  case 210: case 211:
    f.eMagFilter = 1; f.eMinFilter = 0; f.eMipFilter = 1; break;
  case 212:
    f.eMagFilter = 1; f.eMinFilter = 0; f.eMipFilter = 2; break;
  default:
    ASSERTALWAYS("Illegal Metal texture filtering mode.");
    break;
  }
  return f;
}

static CTexParams *_tpCurrentMetal = NULL;

MtlSamplerFlags MimicTexParams_Metal(CTexParams &tpLocal)
{
  ASSERT(&tpLocal != NULL);

  _tpCurrentMetal = &tpLocal;

  if (tpLocal.tp_iFilter != _tpGlobal[0].tp_iFilter) {
    tpLocal.tp_iFilter = _tpGlobal[0].tp_iFilter;
  }
  if (tpLocal.tp_iAnisotropy != _tpGlobal[0].tp_iAnisotropy) {
    tpLocal.tp_iAnisotropy = _tpGlobal[0].tp_iAnisotropy;
  }
  if (tpLocal.tp_eWrapU != _tpGlobal[GFX_iActiveTexUnit].tp_eWrapU
   || tpLocal.tp_eWrapV != _tpGlobal[GFX_iActiveTexUnit].tp_eWrapV) {
    tpLocal.tp_eWrapU = _tpGlobal[GFX_iActiveTexUnit].tp_eWrapU;
    tpLocal.tp_eWrapV = _tpGlobal[GFX_iActiveTexUnit].tp_eWrapV;
  }

  MtlSamplerFlags flags = UnpackFilter_Metal(tpLocal.tp_iFilter);

  if (tpLocal.tp_iAnisotropy > 8)       flags.ctAnisotropy = 16;
  else if (tpLocal.tp_iAnisotropy > 4)  flags.ctAnisotropy = 8;
  else if (tpLocal.tp_iAnisotropy > 2)  flags.ctAnisotropy = 4;
  else if (tpLocal.tp_iAnisotropy > 1)  flags.ctAnisotropy = 2;
  else                                  flags.ctAnisotropy = 1;

  if (tpLocal.tp_eWrapU == GFX_REPEAT) {
    flags.eWrapU = 0;
  } else if (_pGfx->gl_ulFlags & GLF_EXT_EDGECLAMP) {
    flags.eWrapU = 1;
  } else {
    flags.eWrapU = 1;
  }

  if (tpLocal.tp_eWrapV == GFX_REPEAT) {
    flags.eWrapV = 0;
  } else if (_pGfx->gl_ulFlags & GLF_EXT_EDGECLAMP) {
    flags.eWrapV = 1;
  } else {
    flags.eWrapV = 1;
  }

  return flags;
}

void UploadTexture_Metal(uint32_t *piTexture, ULONG *pulTexture, PIX pixSizeU, PIX pixSizeV,
                         ULONG ulFormat, BOOL bUseSubImage)
{
  ASSERT(pulTexture != NULL);
  ASSERT(pixSizeU > 0 && pixSizeV > 0);

  _sfStats.StartTimer(CStatForm::STI_BINDTEXTURE);
  _pfGfxProfile.StartTimer(CGfxProfile::PTI_TEXTUREUPLOADING);

  MtlMipLevel mipmapSizes[32];
  unsigned int mipmapCount = 0;

  PIX pixOffset = 0;
  PIX w = pixSizeU;
  PIX h = pixSizeV;
  while (w > 0 && h > 0)
  {
    if (mipmapCount >= 32) break;
    mipmapSizes[mipmapCount].width = (unsigned int)w;
    mipmapSizes[mipmapCount].height = (unsigned int)h;
    mipmapCount++;

    pixOffset += w * h;
    w >>= 1;
    h >>= 1;

    // end here if there is only one mip-map to upload
    if (_tpCurrentMetal != NULL && _tpCurrentMetal->tp_bSingleMipmap) break;
  }

  _pGfx->gl_MtlMain->InitTexture32Bit(*piTexture, pulTexture, mipmapSizes, mipmapCount, bUseSubImage != 0);

  _pfGfxProfile.IncrementCounter(CGfxProfile::PCI_TEXTUREUPLOADS, 1);
  _pfGfxProfile.IncrementCounter(CGfxProfile::PCI_TEXTUREUPLOADBYTES, pixOffset * 4);
  _sfStats.IncrementCounter(CStatForm::SCI_TEXTUREUPLOADS, 1);
  _sfStats.IncrementCounter(CStatForm::SCI_TEXTUREUPLOADBYTES, pixOffset * 4);
  _pfGfxProfile.StopTimer(CGfxProfile::PTI_TEXTUREUPLOADING);
  _sfStats.StopTimer(CStatForm::STI_BINDTEXTURE);
}

#endif // SE1_METAL
