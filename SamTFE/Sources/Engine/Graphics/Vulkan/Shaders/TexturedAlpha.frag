#version 400

#extension GL_ARB_separate_shader_objects : enable
#extension GL_ARB_shading_language_420pack : enable

layout (set = 1, binding = 0) uniform sampler2D aTexture0;
layout (set = 2, binding = 0) uniform sampler2D aTexture1;
layout (set = 3, binding = 0) uniform sampler2D aTexture2;
layout (set = 4, binding = 0) uniform sampler2D aTexture3;

layout (location = 0) in vec4 inColor;
layout (location = 1) in vec4 inTexCoord0;
layout (location = 2) in vec4 inTexCoord1;
layout (location = 3) in vec4 inTexCoord2;
layout (location = 4) in vec4 inTexCoord3;
layout (location = 5) in vec4 inClipPosition;

layout (location = 0) out vec4 outColor;

layout(push_constant) uniform DrawState
{
   float scale;
   uint useVertexColor;
   uint clipPlaneEnabled;
   uint padding;
} drawState;

layout (std140, set = 0, binding = 0) uniform MainBuffer
{
    mat4 MVP;
    mat4 TextureMatrices[4];
    vec4 ConstantColor;
    vec4 ClipPlane;
} unBuffer;

#define ALPHA_THRESHOLD 0.5

void main()
{
   if (drawState.clipPlaneEnabled != 0 && dot(unBuffer.ClipPlane, inClipPosition) < 0.0)
      discard;

   vec4 uv0 = unBuffer.TextureMatrices[0] * inTexCoord0;
   vec4 uv1 = unBuffer.TextureMatrices[1] * inTexCoord1;
   vec4 uv2 = unBuffer.TextureMatrices[2] * inTexCoord2;
   vec4 uv3 = unBuffer.TextureMatrices[3] * inTexCoord3;
   vec4 vertexColor = drawState.useVertexColor != 0 ? inColor : unBuffer.ConstantColor;

   vec4 c = 
     texture(aTexture0, uv0.xy / uv0.w) * texture(aTexture1, uv1.xy / uv1.w) *
     texture(aTexture2, uv2.xy / uv2.w) * texture(aTexture3, uv3.xy / uv3.w) *
     vertexColor * drawState.scale;

   if (c.a < ALPHA_THRESHOLD)
   {
       discard;
   }

   outColor = c;
}
