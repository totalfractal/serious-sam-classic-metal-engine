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

#ifdef SE1_METAL

#include <Engine/Graphics/Metal/MtlMain.h>

extern FLOAT MtlProjectionMatrix[16];
extern FLOAT MtlViewMatrix[16];

extern void Mtl_MatCopy(float *dest, const float *src);
extern void Mtl_MatSetIdentity(float *result);
extern void Mtl_MatMultiply(float *result, const float *a, const float *b);
extern void Mtl_MatOrtho(float *result, float fLeft, float fRight, float fBottom, float fTop, float fNear, float fFar);
extern void Mtl_MatFrustum(float *result, float fLeft, float fRight, float fBottom, float fTop, float fNear, float fFar);

extern MtlSamplerFlags MimicTexParams_Metal(CTexParams &tpLocal);
extern void UploadTexture_Metal(uint32_t *piTexture, ULONG *pulTexture, PIX pixSizeU, PIX pixSizeV,
                                ULONG ulFormat, BOOL bUseSubImage);

// ============================================================================
//  ENABLE / DISABLE FUNCTIONS
// ============================================================================

static void mtl_EnableTexture(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_abTexture[GFX_iActiveTexUnit] = TRUE;
  _pGfx->gl_MtlMain->gl_MtlState.abTexture[GFX_iActiveTexUnit] = true;
}

static void mtl_DisableTexture(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_abTexture[GFX_iActiveTexUnit] = FALSE;
  _pGfx->gl_MtlMain->gl_MtlState.abTexture[GFX_iActiveTexUnit] = false;
}

static void mtl_EnableDepthTest(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bDepthTest = true;
  GFX_bDepthTest = TRUE;
}

static void mtl_DisableDepthTest(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bDepthTest = false;
  GFX_bDepthTest = FALSE;
}

static void mtl_EnableDepthBias(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bDepthBias = true;
}

static void mtl_DisableDepthBias(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bDepthBias = false;
}

static void mtl_EnableDepthWrite(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bDepthWrite = true;
  GFX_bDepthWrite = TRUE;
}

static void mtl_DisableDepthWrite(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bDepthWrite = false;
  GFX_bDepthWrite = FALSE;
}

static void mtl_EnableAlphaTest(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bAlphaTest = true;
  GFX_bAlphaTest = TRUE;
}

static void mtl_DisableAlphaTest(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bAlphaTest = false;
  GFX_bAlphaTest = FALSE;
}

static void mtl_EnableBlend(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bBlending = true;
  GFX_bBlending = TRUE;
}

static void mtl_DisableBlend(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bBlending = false;
  GFX_bBlending = FALSE;
}

static void mtl_BlendFunc(GfxBlend eSrc, GfxBlend eDst)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.eBlendSrc = eSrc;
  _pGfx->gl_MtlMain->gl_MtlState.eBlendDst = eDst;
  GFX_eBlendSrc = eSrc;
  GFX_eBlendDst = eDst;
}

static void mtl_SetColorMask(ULONG ulColorMask)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _ulCurrentColorMask = ulColorMask;

  const BOOL bR = (ulColorMask & CT_RMASK) == CT_RMASK;
  const BOOL bG = (ulColorMask & CT_GMASK) == CT_GMASK;
  const BOOL bB = (ulColorMask & CT_BMASK) == CT_BMASK;
  const BOOL bA = (ulColorMask & CT_AMASK) == CT_AMASK;

  MtlRenderState &st = _pGfx->gl_MtlMain->gl_MtlState;
  st.bWriteR = bR != 0;
  st.bWriteG = bG != 0;
  st.bWriteB = bB != 0;
  st.bWriteA = bA != 0;
}

static void mtl_DepthFunc(GfxComp eFunc)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.eDepthFunc = eFunc;
  GFX_eDepthFunc = eFunc;
}

static void mtl_DepthRange(FLOAT fMin, FLOAT fMax)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_fMinDepthRange = fMin;
  GFX_fMaxDepthRange = fMax;
  _pGfx->gl_MtlMain->UpdateViewportDepth(fMin, fMax);
}

static void mtl_CullFace(GfxFace eFace)
{
  ASSERT(eFace == GFX_FRONT || eFace == GFX_BACK || eFace == GFX_NONE);
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.eCullFace = eFace;
  GFX_eCullFace = eFace;
}

static void mtl_FrontFace(GfxFace eFace)
{
  ASSERT(eFace == GFX_CW || eFace == GFX_CCW);
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _pGfx->gl_MtlMain->gl_MtlState.bFrontCCW = (eFace == GFX_CCW);
  GFX_bFrontFace = (eFace == GFX_CCW);
}

static void mtl_SetViewMatrix(const FLOAT *pfMatrix/*=NULL*/)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);

  if (pfMatrix == NULL && GFX_bViewMatrix == NONE && gap_bOptimizeStateChanges) return;
  GFX_bViewMatrix = (pfMatrix != NULL);

  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  if (pfMatrix != NULL) {
    Mtl_MatCopy(MtlViewMatrix, pfMatrix);
  } else {
    Mtl_MatSetIdentity(MtlViewMatrix);
  }

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_SetOrtho(const FLOAT fLeft, const FLOAT fRight, const FLOAT fTop,
  const FLOAT fBottom, const FLOAT fNear, const FLOAT fFar, const BOOL bSubPixelAdjust/*=FALSE*/)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);

  if (GFX_fLastL == fLeft && GFX_fLastT == fTop && GFX_fLastN == fNear
    && GFX_fLastR == fRight && GFX_fLastB == fBottom && GFX_fLastF == fFar && gap_bOptimizeStateChanges) return;
  GFX_fLastL = fLeft;   GFX_fLastT = fTop;     GFX_fLastN = fNear;
  GFX_fLastR = fRight;  GFX_fLastB = fBottom;  GFX_fLastF = fFar;

  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  // the engine passes top/bottom in the same order as it does to glOrtho()
  Mtl_MatOrtho(MtlProjectionMatrix, fLeft, fRight, fBottom, fTop, fNear, fFar);

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_SetFrustum(const FLOAT fLeft, const FLOAT fRight,
  const FLOAT fTop, const FLOAT fBottom,
  const FLOAT fNear, const FLOAT fFar)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);

  if (GFX_fLastL == -fLeft && GFX_fLastT == -fTop && GFX_fLastN == -fNear
    && GFX_fLastR == -fRight && GFX_fLastB == -fBottom && GFX_fLastF == -fFar && gap_bOptimizeStateChanges) return;
  GFX_fLastL = -fLeft;   GFX_fLastT = -fTop;     GFX_fLastN = -fNear;
  GFX_fLastR = -fRight;  GFX_fLastB = -fBottom;  GFX_fLastF = -fFar;

  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  Mtl_MatFrustum(MtlProjectionMatrix, fLeft, fRight, fBottom, fTop, fNear, fFar);

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_PolygonMode(GfxPolyMode ePolyMode)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);

  switch (ePolyMode)
  {
  case GFX_POINT: _pGfx->gl_MtlMain->gl_MtlState.ePolyMode = GFX_POINT; break;
  case GFX_LINE:  _pGfx->gl_MtlMain->gl_MtlState.ePolyMode = GFX_LINE;  break;
  case GFX_FILL:  _pGfx->gl_MtlMain->gl_MtlState.ePolyMode = GFX_FILL;  break;
  default: ASSERTALWAYS("Wrong polygon mode!");
  }
}

// ============================================================================
//  TEXTURE MANAGEMENT
// ============================================================================

static void mtl_SetTextureWrapping(enum GfxWrap eWrapU, enum GfxWrap eWrapV)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _tpGlobal[GFX_iActiveTexUnit].tp_eWrapU = eWrapU;
  _tpGlobal[GFX_iActiveTexUnit].tp_eWrapV = eWrapV;
}

static void mtl_GenerateTexture(ULONG &ulTexObject)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _sfStats.StartTimer(CStatForm::STI_BINDTEXTURE);
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);
  ulTexObject = _pGfx->gl_MtlMain->CreateTexture();
  _sfStats.StopTimer(CStatForm::STI_BINDTEXTURE);
  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_DeleteTexture(ULONG &ulTexObject)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  if (ulTexObject == NONE) return;

  _sfStats.StartTimer(CStatForm::STI_BINDTEXTURE);
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);
  _pGfx->gl_MtlMain->AddTextureToDeletion(ulTexObject);
  ulTexObject = NONE;
  _sfStats.StopTimer(CStatForm::STI_BINDTEXTURE);
  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

// ============================================================================
//  VERTEX ARRAYS
// ============================================================================

static void mtl_SetVertexArray(GFXVertex4 *pvtx, INDEX ctVtx)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  ASSERT(ctVtx > 0 && pvtx != NULL && GFX_iActiveTexUnit == 0);
  GFX_ctVertices = ctVtx;
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  CStaticStackArray<MtlVertex> &verts = _pGfx->gl_MtlMain->gl_MtlVerts;
  verts.PopAll();
  MtlVertex *pushed = verts.Push(ctVtx);

  for (INDEX i = 0; i < ctVtx; i++) {
    pushed[i].SetPosition(pvtx[i].x, pvtx[i].y, pvtx[i].z);
    pushed[i].SetColorRGBA(1.0f, 1.0f, 1.0f, 1.0f);
  }

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_SetNormalArray(GFXNormal *pnor)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  ASSERT(pnor != NULL);
  ASSERT(GFX_ctVertices > 0);
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  CStaticStackArray<MtlVertex> &verts = _pGfx->gl_MtlMain->gl_MtlVerts;
  INDEX ctVtx = verts.Count();
  ASSERT(ctVtx > 0);
  ASSERT(ctVtx == GFX_ctVertices);
  for (INDEX i = 0; i < ctVtx; i++) {
    verts[i].SetNormal(pnor[i].nx, pnor[i].ny, pnor[i].nz);
  }

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_SetColorArray(GFXColor *pcol)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  ASSERT(pcol != NULL);
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  CStaticStackArray<MtlVertex> &verts = _pGfx->gl_MtlMain->gl_MtlVerts;
  INDEX ctVtx = verts.Count();
  ASSERT(ctVtx > 0);
  ASSERT(ctVtx == GFX_ctVertices);
  for (INDEX i = 0; i < ctVtx; i++) {
    verts[i].SetColorRGBA(pcol[i].ub.r / 255.0f, pcol[i].ub.g / 255.0f,
      pcol[i].ub.b / 255.0f, pcol[i].ub.a / 255.0f);
  }
  GFX_bColorArray = TRUE;

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_SetTexCoordArray(GFXTexCoord *ptex, BOOL b4/*=FALSE*/)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  ASSERT(ptex != NULL);
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);

  CStaticStackArray<MtlVertex> &verts = _pGfx->gl_MtlMain->gl_MtlVerts;
  INDEX ctVtx = verts.Count();
  ASSERT(ctVtx > 0);
  if (b4) {
    // The engine passes an array of GFXTexCoord4 values in this case; the
    // pointer type is only the historical wrapper signature.
    const GFXTexCoord4 *ptex4 = (const GFXTexCoord4 *)ptex;
    for (INDEX i = 0; i < ctVtx; i++) {
      verts[i].SetTexCoord4(GFX_iActiveTexUnit, ptex4[i].s, ptex4[i].t, ptex4[i].r, ptex4[i].q);
    }
  } else {
    for (INDEX i = 0; i < ctVtx; i++) {
      verts[i].SetTexCoord(GFX_iActiveTexUnit, ptex[i].uv.u, ptex[i].uv.v);
    }
  }

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_SetTextureModulation(INDEX iScale)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  ASSERT(iScale == 1 || iScale == 2);
  GFX_iTexModulation[GFX_iActiveTexUnit] = iScale;
  _pGfx->gl_MtlMain->gl_MtlState.aiTexModulation[GFX_iActiveTexUnit] = iScale;
}

static void mtl_DrawElements(INDEX ctElem, INDEX_T *pidx)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
#ifndef NDEBUG
  if (pidx != NULL) for (INDEX i = 0; i < ctElem; i++) ASSERT(pidx[i] < GFX_ctVertices);
#endif
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);
  _pGfx->gl_ctTotalTriangles += ctElem / 3;

  ASSERT(pidx != NULL);
  ASSERT(_pGfx->gl_MtlMain->gl_MtlVerts.Count() > 0);
  ASSERT(_pGfx->gl_MtlMain->gl_MtlVerts.Count() == GFX_ctVertices);

  _pGfx->gl_MtlMain->DrawTriangles((unsigned int)ctElem, (const unsigned int *)pidx);

  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

static void mtl_Finish(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  _sfStats.StartTimer(CStatForm::STI_GFXAPI);
  _pGfx->gl_MtlMain->WaitForGPU();
  _sfStats.StopTimer(CStatForm::STI_GFXAPI);
}

// ============================================================================
//  EMPTY / NO-OP WRAPPERS
// ============================================================================

static void mtl_EnableColorArray(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bColorArray = TRUE;
}
static void mtl_DisableColorArray(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bColorArray = FALSE;
}
static void mtl_LockArrays(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
}
static void mtl_EnableDither(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bDithering = FALSE;
}
static void mtl_DisableDither(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bDithering = FALSE;
}
static void mtl_EnableClipping(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bClipping = FALSE;
}
static void mtl_DisableClipping(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bClipping = FALSE;
}
static void mtl_EnableClipPlane(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bClipPlane = TRUE;
}
static void mtl_DisableClipPlane(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bClipPlane = FALSE;
}
static void mtl_ClipPlane(const DOUBLE *pdViewPlane)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  ASSERT(pdViewPlane != NULL);
  for (INDEX i = 0; i < 4; i++) _pGfx->gl_MtlMain->gl_MtlClipPlane[i] = pdViewPlane[i];
}
static void mtl_EnableTruform(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bTruform = FALSE;
}
static void mtl_DisableTruform(void)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  GFX_bTruform = FALSE;
}
static void mtl_SetTextureMatrix(const FLOAT *pfMatrix/*=NULL*/)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  FLOAT *pfDest = _pGfx->gl_MtlMain->gl_MtlTextureMatrix[GFX_iActiveTexUnit];
  if (pfMatrix != NULL) {
    memcpy(pfDest, pfMatrix, 16 * sizeof(FLOAT));
  } else {
    memset(pfDest, 0, 16 * sizeof(FLOAT));
    pfDest[0] = pfDest[5] = pfDest[10] = pfDest[15] = 1.0f;
  }
}
static void mtl_SetConstantColor(COLOR col)
{
  ASSERT(_pGfx->gl_eCurrentAPI == GAT_MTL);
  UBYTE r, g, b, a;
  ColorToRGBA(col, r, g, b, a);
  FLOAT *pfColor = _pGfx->gl_MtlMain->gl_MtlConstantColor;
  pfColor[0] = r / 255.0f;
  pfColor[1] = g / 255.0f;
  pfColor[2] = b / 255.0f;
  pfColor[3] = a / 255.0f;
  GFX_bColorArray = FALSE;
}

#endif // SE1_METAL
