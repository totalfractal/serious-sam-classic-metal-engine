#version 400
#extension GL_ARB_separate_shader_objects : enable
#extension GL_ARB_shading_language_420pack : enable

layout (location = 0) in vec4 inPosition;
layout (location = 1) in vec4 inColor;
layout (location = 2) in vec4 inNormal;
layout (location = 3) in vec4 inTexCoord0;
layout (location = 4) in vec4 inTexCoord1;
layout (location = 5) in vec4 inTexCoord2;
layout (location = 6) in vec4 inTexCoord3;

layout (location = 0) out vec4 outColor;
layout (location = 1) out vec4 outTexCoord0;
layout (location = 2) out vec4 outTexCoord1;
layout (location = 3) out vec4 outTexCoord2;
layout (location = 4) out vec4 outTexCoord3;
layout (location = 5) out vec4 outClipPosition;

layout (std140, set = 0, binding = 0) uniform MainBuffer
{
    mat4 MVP;
    mat4 TextureMatrices[4];
    vec4 ConstantColor;
    vec4 ClipPlane;
} unBuffer;

void main() 
{
    outColor = inColor;
    outTexCoord0 = inTexCoord0;
    outTexCoord1 = inTexCoord1;
    outTexCoord2 = inTexCoord2;
    outTexCoord3 = inTexCoord3;

    outClipPosition = unBuffer.MVP * inPosition;
    gl_Position = outClipPosition;
}
