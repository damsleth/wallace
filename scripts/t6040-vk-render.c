/* Headless offscreen Vulkan workloads; no WSI or rig access. One selected Vulkan device.
 * Usage:
 *   t6040-vk-render --seconds 1..60                       64x64 draw, every frame read back
 *   t6040-vk-render --size W [--verify-every N] --seconds S
 *       full-target integer-heavy draw at WxW, readback check every N frames (default 60), fps line every 5 s
 *   t6040-vk-render --alloc-mib N --chunk-mib C [--seconds S]
 *       N MiB of device-local buffers in C MiB chunks, GPU-filled; random 64 KiB windows read back for S s (60)
 *   t6040-vk-render --hang --i-am-attended                endless compute loop; expects VK_ERROR_DEVICE_LOST
 *   t6040-vk-render --oob robust|bda --i-am-attended      robustBufferAccess2 reads/writes, or one load at a freed BDA
 * Exit: 0 pass, 1 failure, 3 allocation refused, 4 MemAvailable < 2 GiB, 5 VK_ERROR_DEVICE_LOST (new modes),
 *       6 an expected device loss did not happen. Writes nothing outside its own Vulkan objects. */
#define _POSIX_C_SOURCE 200809L
#include <vulkan/vulkan.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "vert.h"
#include "frag.h"
#include "comp.h"
#include "bda.h"

#define SIDE 64
#define WINDOW 65536u
#define LOW_KIB 2097152ull
#define USAGE "usage: t6040-vk-render --seconds 1..60 | --size W [--verify-every N] --seconds S |\n" \
    "  --alloc-mib N --chunk-mib C [--seconds S] | --hang --i-am-attended | --oob robust|bda --i-am-attended"
#define CHECK(call) do { VkResult r_ = (call); if (r_ != VK_SUCCESS) { \
    fprintf(stderr, "%s failed: %d\n", #call, (int)r_); \
    if (new_mode && r_ == VK_ERROR_DEVICE_LOST) { lost(#call); } exit(1); } } while (0)

static int new_mode;
static uint64_t t0;
static VkInstance instance;
static VkPhysicalDevice physical;
static VkPhysicalDeviceProperties properties;
static VkDevice device;
static VkQueue queue;
static uint32_t family;
static VkCommandPool pool;
static VkCommandBuffer command;
static VkFence fence;

static void fail(const char *message) { fprintf(stderr, "%s\n", message); exit(1); }
static uint64_t now_ns(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) fail("clock_gettime failed");
    return (uint64_t)t.tv_sec * 1000000000ull + (uint64_t)t.tv_nsec;
}
static uint64_t elapsed_ms(void) { return (now_ns() - t0) / 1000000ull; }
/* No teardown: destroying a lost or hung device can block. The kernel frees the GPU objects with the fd. */
static void lost(const char *call) {
    printf("VK_DEVICE_LOST call=%s elapsed_ms=%" PRIu64 "\n", call, elapsed_ms());
    fflush(NULL);
    _exit(5);
}
static unsigned number(const char *s, unsigned lo, unsigned hi, const char *what) {
    unsigned long v = 0;
    for (const char *p = s ? s : ""; *p && v <= hi; ++p) v = (*p >= '0' && *p <= '9') ? v * 10 + (unsigned)(*p - '0') : hi + 1ul;
    if (!s || !*s || v < lo || v > hi) { fprintf(stderr, "%s must be an integer in %u..%u\n", what, lo, hi); exit(1); }
    return (unsigned)v;
}
static uint32_t memory_type(uint32_t bits, VkMemoryPropertyFlags flags) {
    VkPhysicalDeviceMemoryProperties p;
    vkGetPhysicalDeviceMemoryProperties(physical, &p);
    for (uint32_t i = 0; i < p.memoryTypeCount; ++i)
        if ((bits & (1u << i)) && (p.memoryTypes[i].propertyFlags & flags) == flags) return i;
    fail("no compatible Vulkan memory type");
    return 0;
}
static VkShaderModule shader(const uint32_t *code, size_t size) {
    VkShaderModule module;
    VkShaderModuleCreateInfo info = { .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = size, .pCode = code };
    CHECK(vkCreateShaderModule(device, &info, NULL, &module));
    return module;
}
static const char *result_name(VkResult r) {
    return r == VK_ERROR_OUT_OF_DEVICE_MEMORY ? "VK_ERROR_OUT_OF_DEVICE_MEMORY" :
           r == VK_ERROR_OUT_OF_HOST_MEMORY ? "VK_ERROR_OUT_OF_HOST_MEMORY" : "VK_RESULT_OTHER";
}
static unsigned long long mem_available_kib(void) {
    char line[128];
    unsigned long long kib = 0;
    FILE *f = fopen("/proc/meminfo", "r");
    if (!f) fail("cannot read /proc/meminfo");
    while (fgets(line, sizeof(line), f) && sscanf(line, "MemAvailable: %llu kB", &kib) != 1) {}
    fclose(f);
    if (!kib) fail("no MemAvailable in /proc/meminfo");
    return kib;
}
static void memory_guard(void) {
    unsigned long long kib = mem_available_kib();
    if (kib >= LOW_KIB) return;
    printf("VK_MEM_LOWMEM avail_kib=%llu elapsed_ms=%" PRIu64 "\n", kib, elapsed_ms());
    exit(4);
}

/* Instance, first device, a queue family with `need`, the device (optional feature chain and extension),
 * one command buffer and one fence. */
static void setup(uint32_t api, VkQueueFlags need, const void *features, const char *extension) {
    VkApplicationInfo app = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "t6040-vk-render", .apiVersion = api };
    VkInstanceCreateInfo instance_info = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
    CHECK(vkCreateInstance(&instance_info, NULL, &instance));
    uint32_t count = 0;
    CHECK(vkEnumeratePhysicalDevices(instance, &count, NULL));
    if (!count) fail("no Vulkan physical device");
    VkPhysicalDevice *devices = calloc(count, sizeof(*devices));
    if (!devices) fail("out of memory");
    CHECK(vkEnumeratePhysicalDevices(instance, &count, devices));
    if (!count) fail("no Vulkan physical device");
    physical = devices[0];
    free(devices);
    vkGetPhysicalDeviceProperties(physical, &properties);
    printf("VK_RENDER_DEVICE %s\n", properties.deviceName);
    fflush(stdout);
    if (extension) {
        uint32_t n = 0, found = 0;
        CHECK(vkEnumerateDeviceExtensionProperties(physical, NULL, &n, NULL));
        VkExtensionProperties *e = calloc(n ? n : 1, sizeof(*e));
        if (!e) fail("out of memory");
        CHECK(vkEnumerateDeviceExtensionProperties(physical, NULL, &n, e));
        for (uint32_t i = 0; i < n; ++i) found |= !strcmp(e[i].extensionName, extension);
        free(e);
        if (!found) { fprintf(stderr, "device lacks %s\n", extension); exit(1); }
    }
    uint32_t queue_count = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &queue_count, NULL);
    VkQueueFamilyProperties *families = calloc(queue_count, sizeof(*families));
    if (!families) fail("no queue families or out of memory");
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &queue_count, families);
    family = 0;
    while (family < queue_count && ((families[family].queueFlags & need) != need || !families[family].queueCount)) ++family;
    free(families);
    if (family == queue_count) fail(need & VK_QUEUE_GRAPHICS_BIT ? "no graphics queue" : "no compute queue");
    float priority = 1.0f;
    VkDeviceQueueCreateInfo queue_info = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &priority };
    VkDeviceCreateInfo device_info = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext = features,
        .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue_info,
        .enabledExtensionCount = extension ? 1 : 0, .ppEnabledExtensionNames = &extension };
    CHECK(vkCreateDevice(physical, &device_info, NULL, &device));
    vkGetDeviceQueue(device, family, 0, &queue);
    VkCommandPoolCreateInfo pool_info = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex = family };
    CHECK(vkCreateCommandPool(device, &pool_info, NULL, &pool));
    VkCommandBufferAllocateInfo command_info = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
    CHECK(vkAllocateCommandBuffers(device, &command_info, &command));
    VkFenceCreateInfo fence_info = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    CHECK(vkCreateFence(device, &fence_info, NULL, &fence));
}
static void teardown(void) {
    vkDestroyFence(device, fence, NULL);
    vkDestroyCommandPool(device, pool, NULL);
    vkDestroyDevice(device, NULL);
    vkDestroyInstance(instance, NULL);
}
/* Allocation and bind results are returned, not checked: the memory ladder reports a refusal. */
static VkResult make_buffer(VkDeviceSize size, VkBufferUsageFlags usage, VkMemoryPropertyFlags flags,
                            VkMemoryAllocateFlags allocate_flags, VkBuffer *buffer, VkDeviceMemory *memory) {
    VkBufferCreateInfo buffer_info = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size, .usage = usage, .sharingMode = VK_SHARING_MODE_EXCLUSIVE };
    CHECK(vkCreateBuffer(device, &buffer_info, NULL, buffer));
    VkMemoryRequirements requirements;
    vkGetBufferMemoryRequirements(device, *buffer, &requirements);
    VkMemoryAllocateFlagsInfo flags_info = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO, .flags = allocate_flags };
    VkMemoryAllocateInfo alloc = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = allocate_flags ? &flags_info : NULL,
        .allocationSize = requirements.size, .memoryTypeIndex = memory_type(requirements.memoryTypeBits, flags) };
    *memory = VK_NULL_HANDLE;
    VkResult r = vkAllocateMemory(device, &alloc, NULL, memory);
    return r != VK_SUCCESS ? r : vkBindBufferMemory(device, *buffer, *memory, 0);
}
static void free_buffer(VkBuffer buffer, VkDeviceMemory memory) {
    vkDestroyBuffer(device, buffer, NULL);
    if (memory) vkFreeMemory(device, memory, NULL);
}

static int render(unsigned seconds, uint32_t side, unsigned verify_every, uint32_t iterations) {
    setup(new_mode ? VK_API_VERSION_1_2 : VK_API_VERSION_1_0, VK_QUEUE_GRAPHICS_BIT, NULL, NULL);
    VkImageFormatProperties format_properties;
    CHECK(vkGetPhysicalDeviceImageFormatProperties(physical, VK_FORMAT_R8G8B8A8_UNORM,
        VK_IMAGE_TYPE_2D, VK_IMAGE_TILING_OPTIMAL, VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        0, &format_properties));
    if (format_properties.maxExtent.width < side || format_properties.maxExtent.height < side)
        fail("offscreen image extent unsupported");

    VkImageCreateInfo image_info = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = VK_IMAGE_TYPE_2D, .format = VK_FORMAT_R8G8B8A8_UNORM,
        .extent = { side, side, 1 }, .mipLevels = 1, .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT, .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE, .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED };
    VkImage image;
    CHECK(vkCreateImage(device, &image_info, NULL, &image));
    VkMemoryRequirements requirements;
    vkGetImageMemoryRequirements(device, image, &requirements);
    VkMemoryAllocateInfo image_alloc = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = requirements.size, .memoryTypeIndex = memory_type(requirements.memoryTypeBits, 0) };
    VkDeviceMemory image_memory;
    CHECK(vkAllocateMemory(device, &image_alloc, NULL, &image_memory));
    CHECK(vkBindImageMemory(device, image, image_memory, 0));
    VkImageViewCreateInfo view_info = { .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image, .viewType = VK_IMAGE_VIEW_TYPE_2D, .format = VK_FORMAT_R8G8B8A8_UNORM,
        .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 } };
    VkImageView view;
    CHECK(vkCreateImageView(device, &view_info, NULL, &view));

    VkBuffer buffer;
    VkDeviceMemory buffer_memory;
    CHECK(make_buffer((VkDeviceSize)side * side * 4, VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0, &buffer, &buffer_memory));
    uint8_t *pixels;
    CHECK(vkMapMemory(device, buffer_memory, 0, VK_WHOLE_SIZE, 0, (void **)&pixels));

    VkAttachmentDescription attachment = { .format = VK_FORMAT_R8G8B8A8_UNORM, .samples = VK_SAMPLE_COUNT_1_BIT,
        .loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, .storeOp = VK_ATTACHMENT_STORE_OP_STORE,
        .stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE, .stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED, .finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL };
    VkAttachmentReference reference = { 0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL };
    VkSubpassDescription subpass = { .pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS,
        .colorAttachmentCount = 1, .pColorAttachments = &reference };
    VkRenderPassCreateInfo render_info = { .sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO,
        .attachmentCount = 1, .pAttachments = &attachment, .subpassCount = 1, .pSubpasses = &subpass };
    VkRenderPass pass;
    CHECK(vkCreateRenderPass(device, &render_info, NULL, &pass));
    VkFramebufferCreateInfo framebuffer_info = { .sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
        .renderPass = pass, .attachmentCount = 1, .pAttachments = &view, .width = side, .height = side, .layers = 1 };
    VkFramebuffer framebuffer;
    CHECK(vkCreateFramebuffer(device, &framebuffer_info, NULL, &framebuffer));

    VkShaderModule vertex = shader(vert_spv, sizeof(vert_spv));
    VkShaderModule fragment = shader(frag_spv, sizeof(frag_spv));
    VkPipelineShaderStageCreateInfo stages[] = {
        { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_VERTEX_BIT, .module = vertex, .pName = "main" },
        { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_FRAGMENT_BIT, .module = fragment, .pName = "main" }
    };
    struct { float color[4]; uint32_t iterations, mask; } constants = { .iterations = iterations };
    VkPushConstantRange push = { .stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT, .offset = 0, .size = sizeof(constants) };
    VkPipelineLayoutCreateInfo layout_info = { .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .pushConstantRangeCount = 1, .pPushConstantRanges = &push };
    VkPipelineLayout layout;
    CHECK(vkCreatePipelineLayout(device, &layout_info, NULL, &layout));
    VkPipelineVertexInputStateCreateInfo vertex_input = { .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO };
    VkPipelineInputAssemblyStateCreateInfo assembly = { .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST };
    VkViewport viewport = { 0, 0, (float)side, (float)side, 0, 1 };
    VkRect2D scissor = { {0, 0}, {side, side} };
    VkPipelineViewportStateCreateInfo viewport_state = { .sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        .viewportCount = 1, .pViewports = &viewport, .scissorCount = 1, .pScissors = &scissor };
    VkPipelineRasterizationStateCreateInfo raster = { .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .polygonMode = VK_POLYGON_MODE_FILL, .cullMode = VK_CULL_MODE_NONE, .frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE, .lineWidth = 1.0f };
    VkPipelineMultisampleStateCreateInfo multisample = { .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .rasterizationSamples = VK_SAMPLE_COUNT_1_BIT };
    VkPipelineColorBlendAttachmentState blend_attachment = { .colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
        VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT };
    VkPipelineColorBlendStateCreateInfo blend = { .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .attachmentCount = 1, .pAttachments = &blend_attachment };
    VkGraphicsPipelineCreateInfo pipeline_info = { .sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .stageCount = 2, .pStages = stages, .pVertexInputState = &vertex_input, .pInputAssemblyState = &assembly,
        .pViewportState = &viewport_state, .pRasterizationState = &raster, .pMultisampleState = &multisample,
        .pColorBlendState = &blend, .layout = layout, .renderPass = pass, .subpass = 0 };
    VkPipeline pipeline;
    CHECK(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, &pipeline_info, NULL, &pipeline));
    vkDestroyShaderModule(device, vertex, NULL);
    vkDestroyShaderModule(device, fragment, NULL);

    VkCommandBufferBeginInfo begin = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
    VkClearValue clear = { .color = { .float32 = {0, 0, 0, 0} } };
    VkRenderPassBeginInfo render_begin = { .sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
        .renderPass = pass, .framebuffer = framebuffer, .renderArea = { {0, 0}, {side, side} },
        .clearValueCount = 1, .pClearValues = &clear };
    VkImageMemoryBarrier image_barrier = { .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, .newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = image, .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 } };
    VkBufferImageCopy copy = { .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 },
        .imageExtent = { side, side, 1 } };
    VkBufferMemoryBarrier buffer_barrier = { .sType = VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT, .dstAccessMask = VK_ACCESS_HOST_READ_BIT,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .buffer = buffer, .offset = 0, .size = VK_WHOLE_SIZE };
    VkSubmitInfo submit = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &command };
    uint64_t start = now_ns(), elapsed, frames = 0, verified = 0, last_frames = 0, last_report = start;
    do {
        int check = frames % verify_every == 0;
        uint8_t expected[4] = { (uint8_t)frames, (uint8_t)(frames >> 8), (uint8_t)(frames >> 16), 255 };
        for (int c = 0; c < 4; ++c) constants.color[c] = expected[c] / 255.0f;
        CHECK(vkResetCommandBuffer(command, 0));
        CHECK(vkBeginCommandBuffer(command, &begin));
        vkCmdBeginRenderPass(command, &render_begin, VK_SUBPASS_CONTENTS_INLINE);
        vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
        vkCmdPushConstants(command, layout, VK_SHADER_STAGE_FRAGMENT_BIT, 0, sizeof(constants), &constants);
        vkCmdDraw(command, 3, 1, 0, 0);
        vkCmdEndRenderPass(command);
        if (check) {
            vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                0, 0, NULL, 0, NULL, 1, &image_barrier);
            vkCmdCopyImageToBuffer(command, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buffer, 1, &copy);
            vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT,
                0, 0, NULL, 1, &buffer_barrier, 0, NULL);
        }
        CHECK(vkEndCommandBuffer(command));
        CHECK(vkQueueSubmit(queue, 1, &submit, fence));
        CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, 5000000000ull));
        for (size_t i = 0; check && i < (size_t)side * side; ++i) {
            if (memcmp(pixels + i * 4, expected, 4)) {
                fprintf(stderr, "pixel mismatch frame=%" PRIu64 " pixel=%zu got=%u,%u,%u,%u expected=%u,%u,%u,%u\n",
                    frames, i, pixels[i*4], pixels[i*4+1], pixels[i*4+2], pixels[i*4+3],
                    expected[0], expected[1], expected[2], expected[3]);
                return 1;
            }
        }
        verified += check;
        ++frames;
        CHECK(vkResetFences(device, 1, &fence));
        uint64_t now = now_ns();
        elapsed = now - start;
        if (new_mode && now - last_report >= 5000000000ull) {
            printf("VK_RENDER_FPS t_s=%" PRIu64 " frames=%" PRIu64 " fps=%.1f\n", (uint64_t)(elapsed / 1000000000ull), frames,
                (double)(frames - last_frames) * 1e9 / (double)(now - last_report));
            last_frames = frames;
            last_report = now;
        }
    } while (elapsed < (uint64_t)seconds * 1000000000ull);
    vkDestroyPipeline(device, pipeline, NULL);
    vkDestroyPipelineLayout(device, layout, NULL);
    vkDestroyFramebuffer(device, framebuffer, NULL);
    vkDestroyRenderPass(device, pass, NULL);
    vkUnmapMemory(device, buffer_memory);
    free_buffer(buffer, buffer_memory);
    vkDestroyImageView(device, view, NULL);
    vkDestroyImage(device, image, NULL);
    vkFreeMemory(device, image_memory, NULL);
    teardown();
    if (new_mode) printf("VK_RENDER_PASS size=%u seconds=%u frames=%" PRIu64 " verified=%" PRIu64 " elapsed_ms=%" PRIu64 "\n",
        side, seconds, frames, verified, (uint64_t)(elapsed / 1000000ull));
    else printf("VK_RENDER_PASS seconds=%u frames=%" PRIu64 " verified=%" PRIu64 " elapsed_ms=%" PRIu64 "\n",
        seconds, frames, frames, (uint64_t)(elapsed / 1000000ull));
    return 0;
}

/* Compute objects shared by the memory, hang and OOB modes: one storage-buffer binding and a push range. */
static VkDescriptorSetLayout set_layout;
static VkPipelineLayout compute_layout;
static VkDescriptorPool descriptor_pool;
static VkDescriptorSet set;
static VkPipeline compute;
struct push { uint32_t chunk, base, count, mode; };
static void compute_setup(const uint32_t *code, size_t size, uint32_t push_size) {
    VkDescriptorSetLayoutBinding binding = { 0, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, NULL };
    VkDescriptorSetLayoutCreateInfo set_info = { .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = 1, .pBindings = &binding };
    CHECK(vkCreateDescriptorSetLayout(device, &set_info, NULL, &set_layout));
    VkPushConstantRange push = { VK_SHADER_STAGE_COMPUTE_BIT, 0, push_size };
    VkPipelineLayoutCreateInfo layout_info = { .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = 1, .pSetLayouts = &set_layout, .pushConstantRangeCount = 1, .pPushConstantRanges = &push };
    CHECK(vkCreatePipelineLayout(device, &layout_info, NULL, &compute_layout));
    VkDescriptorPoolSize pool_size = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1 };
    VkDescriptorPoolCreateInfo pool_info = { .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = 1, .poolSizeCount = 1, .pPoolSizes = &pool_size };
    CHECK(vkCreateDescriptorPool(device, &pool_info, NULL, &descriptor_pool));
    VkDescriptorSetAllocateInfo alloc = { .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = descriptor_pool, .descriptorSetCount = 1, .pSetLayouts = &set_layout };
    CHECK(vkAllocateDescriptorSets(device, &alloc, &set));
    VkShaderModule module = shader(code, size);
    VkComputePipelineCreateInfo info = { .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_COMPUTE_BIT,
                   .module = module, .pName = "main" }, .layout = compute_layout };
    CHECK(vkCreateComputePipelines(device, VK_NULL_HANDLE, 1, &info, NULL, &compute));
    vkDestroyShaderModule(device, module, NULL);
}
static void compute_teardown(void) {
    vkDestroyPipeline(device, compute, NULL);
    vkDestroyDescriptorPool(device, descriptor_pool, NULL);
    vkDestroyPipelineLayout(device, compute_layout, NULL);
    vkDestroyDescriptorSetLayout(device, set_layout, NULL);
}
static void bind_storage(VkBuffer buffer, VkDeviceSize range) {
    VkDescriptorBufferInfo info = { buffer, 0, range };
    VkWriteDescriptorSet write = { .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set, .dstBinding = 0,
        .descriptorCount = 1, .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .pBufferInfo = &info };
    vkUpdateDescriptorSets(device, 1, &write, 0, NULL);
}
static void begin_compute(void) {
    VkCommandBufferBeginInfo begin = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
    CHECK(vkResetCommandBuffer(command, 0));
    CHECK(vkBeginCommandBuffer(command, &begin));
    vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, compute);
    vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE, compute_layout, 0, 1, &set, 0, NULL);
}
/* Makes shader and transfer writes visible to later transfers and to the host. */
static void barrier(void) {
    VkMemoryBarrier b = { .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_HOST_READ_BIT };
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT,
        VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT | VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &b, 0, NULL, 0, NULL);
}
/* Submit and wait; returns the result so a caller can tell a refusal, a timeout or a loss apart. */
static VkResult submit_wait(uint64_t timeout_ns) {
    CHECK(vkEndCommandBuffer(command));
    VkSubmitInfo submit = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &command };
    VkResult r = vkQueueSubmit(queue, 1, &submit, fence);
    if (r == VK_ERROR_DEVICE_LOST) lost("vkQueueSubmit");
    if (r == VK_SUCCESS) r = vkWaitForFences(device, 1, &fence, VK_TRUE, timeout_ns);
    if (r == VK_ERROR_DEVICE_LOST) lost("vkWaitForFences");
    if (r == VK_SUCCESS) CHECK(vkResetFences(device, 1, &fence));
    return r;
}

/* A killed job may still signal its fence; the loss then shows on the next submit, which goes to lost(). */
static VkResult probe(VkResult r) {
    if (r != VK_SUCCESS) return r;
    begin_compute();
    return submit_wait(5000000000ull);
}
static uint32_t pattern(uint32_t chunk, uint32_t i) {
    uint32_t v = (i ^ (chunk * 0x9E3779B9u)) * 0x85EBCA6Bu;
    return v ^ (v >> 13);
}
static int alloc_mode(unsigned mib, unsigned chunk_mib, unsigned seconds) {
    setup(VK_API_VERSION_1_2, VK_QUEUE_COMPUTE_BIT, NULL, NULL);
    VkPhysicalDeviceMaintenance3Properties m3 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_3_PROPERTIES };
    VkPhysicalDeviceProperties2 p2 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &m3 };
    vkGetPhysicalDeviceProperties2(physical, &p2);
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(physical, &mp);
    uint64_t chunk = (uint64_t)chunk_mib << 20;
    printf("VK_MEM_LIMITS heap0_mib=%" PRIu64 " max_alloc_mib=%" PRIu64 " max_storage_range=%u avail_kib=%llu\n",
        (uint64_t)(mp.memoryHeaps[0].size >> 20), (uint64_t)(m3.maxMemoryAllocationSize >> 20),
        properties.limits.maxStorageBufferRange, mem_available_kib());
    if (chunk > m3.maxMemoryAllocationSize) fail("--chunk-mib exceeds maxMemoryAllocationSize");
    if (chunk > properties.limits.maxStorageBufferRange) fail("--chunk-mib exceeds maxStorageBufferRange");
    unsigned count = (mib + chunk_mib - 1) / chunk_mib, filled = 0, done_mib = 0;
    VkBuffer *chunks = calloc(count, sizeof(*chunks)), staging;
    VkDeviceMemory *memory = calloc(count, sizeof(*memory)), staging_memory;
    uint32_t *words, *window_mib = calloc(count, sizeof(*window_mib));
    if (!chunks || !memory || !window_mib) fail("out of memory");
    CHECK(make_buffer(WINDOW, VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0, &staging, &staging_memory));
    CHECK(vkMapMemory(device, staging_memory, 0, VK_WHOLE_SIZE, 0, (void **)&words));
    compute_setup(comp_spv, sizeof(comp_spv), sizeof(struct push));
    VkResult refused = VK_SUCCESS;
    uint64_t iterations = 0, rng = 0x9E3779B97F4A7C15ull;
    /* Copies 64 KiB at word `offset` of chunk k to the host and checks it against the pattern. */
#define VERIFY(k, offset) do { \
        begin_compute(); \
        VkBufferCopy region = { (VkDeviceSize)(offset) * 4, 0, WINDOW }; \
        vkCmdCopyBuffer(command, chunks[k], staging, 1, &region); \
        barrier(); \
        CHECK(submit_wait(5000000000ull)); \
        for (uint32_t j = 0; j < WINDOW / 4; ++j) if (words[j] != pattern(k, (uint32_t)(offset) + j)) { \
            fprintf(stderr, "VK_MEM_MISMATCH chunk=%u word=%u got=0x%08x expected=0x%08x\n", (unsigned)(k), \
                (unsigned)(offset) + j, words[j], pattern(k, (uint32_t)(offset) + j)); exit(1); } \
    } while (0)
    for (unsigned k = 0; k < count && refused == VK_SUCCESS; ++k) {
        memory_guard();
        window_mib[k] = k + 1 < count ? chunk_mib : mib - k * chunk_mib;
        uint32_t n = (uint32_t)(((uint64_t)window_mib[k] << 20) / 4);
        refused = make_buffer((VkDeviceSize)window_mib[k] << 20, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, 0, &chunks[k], &memory[k]);
        filled = k + 1;
        if (refused != VK_SUCCESS) break;
        bind_storage(chunks[k], VK_WHOLE_SIZE);
        begin_compute();
        for (uint32_t base = 0; base < n; base += 65535u * 64u) {
            struct push push = { k, base, n, 0 };
            vkCmdPushConstants(command, compute_layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof(push), &push);
            uint32_t left = (n - base + 63u) / 64u;
            vkCmdDispatch(command, left < 65535u ? left : 65535u, 1, 1);
        }
        barrier();
        refused = submit_wait(10000000000ull);
        if (refused != VK_SUCCESS) break;
        VERIFY(k, 0);
        VERIFY(k, n - WINDOW / 4);
        done_mib += window_mib[k];
    }
    if (refused == VK_ERROR_OUT_OF_DEVICE_MEMORY || refused == VK_ERROR_OUT_OF_HOST_MEMORY)
        printf("VK_MEM_ENOMEM at=%u chunk=%u result=%s(%d) elapsed_ms=%" PRIu64 "\n", done_mib, filled - 1,
            result_name(refused), (int)refused, elapsed_ms());
    else if (refused != VK_SUCCESS) { fprintf(stderr, "chunk %u failed: %d\n", filled - 1, (int)refused); exit(1); }
    else {
        printf("VK_MEM_HELD mib=%u chunks=%u elapsed_ms=%" PRIu64 "\n", done_mib, count, elapsed_ms());
        uint64_t start = now_ns();
        do {
            memory_guard();
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17;
            unsigned k = (unsigned)(rng % count);
            uint32_t span = (uint32_t)(((uint64_t)window_mib[k] << 20) / 4) - WINDOW / 4 + 1;
            VERIFY(k, (uint32_t)((rng >> 32) % span));
            ++iterations;
        } while (now_ns() - start < (uint64_t)seconds * 1000000000ull);
    }
    for (unsigned k = 0; k < filled; ++k) free_buffer(chunks[k], memory[k]);
    vkUnmapMemory(device, staging_memory);
    free_buffer(staging, staging_memory);
    compute_teardown();
    teardown();
    if (refused != VK_SUCCESS) return 3;
    printf("VK_MEM_PASS mib=%u chunks=%u chunk_mib=%u iterations=%" PRIu64 " verified_kib=%" PRIu64 " elapsed_ms=%" PRIu64 "\n",
        mib, count, chunk_mib, iterations, (uint64_t)((iterations + 2ull * count) * (WINDOW / 1024)), elapsed_ms());
    return 0;
}

/* Attended only: an endless compute loop, robustBufferAccess2 out-of-bounds access, or one load
 * through a freed buffer device address. A loss of the device is the expected result for --hang and bda. */
static int fault_mode(int hang, const char *oob) {
    int robust = oob && !strcmp(oob, "robust");
    VkPhysicalDeviceRobustness2FeaturesEXT robust2 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT,
        .robustBufferAccess2 = VK_TRUE };
    VkPhysicalDeviceBufferDeviceAddressFeatures bda = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES,
        .bufferDeviceAddress = VK_TRUE };
    VkPhysicalDeviceFeatures2 features = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
        .pNext = robust ? (void *)&robust2 : (void *)&bda, .features.robustBufferAccess = (VkBool32)robust };
    setup(VK_API_VERSION_1_2, VK_QUEUE_COMPUTE_BIT, hang ? NULL : &features, robust ? VK_EXT_ROBUSTNESS_2_EXTENSION_NAME : NULL);
    VkBuffer buffer;
    VkDeviceMemory memory;
    uint32_t *w;
    CHECK(make_buffer(WINDOW, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT |
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0, &buffer, &memory));
    CHECK(vkMapMemory(device, memory, 0, VK_WHOLE_SIZE, 0, (void **)&w));
    for (uint32_t i = 0; i < WINDOW / 4; ++i) w[i] = 0xA5A5A5A5u;
    VkResult r;
    if (oob && !robust) {
        VkBuffer target;
        VkDeviceMemory target_memory;
        CHECK(make_buffer(16u << 20, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT, &target, &target_memory));
        VkBufferDeviceAddressInfo info = { .sType = VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO, .buffer = target };
        VkDeviceAddress va = vkGetBufferDeviceAddress(device, &info) + (8u << 20);
        free_buffer(target, target_memory);
        compute_setup(bda_spv, sizeof(bda_spv), sizeof(va));
        bind_storage(buffer, VK_WHOLE_SIZE);
        begin_compute();
        vkCmdPushConstants(command, compute_layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof(va), &va);
        vkCmdDispatch(command, 1, 1, 1);
        barrier();
        printf("VK_OOB_BDA_SUBMIT va=0x%" PRIx64 " (freed 16 MiB buffer + 8 MiB)\n", (uint64_t)va);
        fflush(stdout);
        r = probe(submit_wait(30000000000ull));
        if (r != VK_SUCCESS) { fprintf(stderr, "bda submit: %d\n", (int)r); exit(1); }
        printf("VK_OOB_BDA_NO_FAULT value=0x%08x elapsed_ms=%" PRIu64 "\n", w[0], elapsed_ms());
        fflush(NULL);
        _exit(6);
    }
    compute_setup(comp_spv, sizeof(comp_spv), sizeof(struct push));
    /* robust: the descriptor covers words 0..255 of the 16384; word 1000 and 16000 lie inside the allocation. */
    bind_storage(buffer, robust ? 1024 : VK_WHOLE_SIZE);
    w[1] = 0;
    struct push push = { 0, robust ? 1000u : 0u, robust ? 16000u : 1u, robust ? 2u : 1u };
    begin_compute();
    vkCmdPushConstants(command, compute_layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof(push), &push);
    vkCmdDispatch(command, 1, 1, 1);
    barrier();
    if (hang) {
        printf("VK_HANG_SUBMIT\n");
        fflush(stdout);
        r = probe(submit_wait(30000000000ull));
        printf("VK_HANG_NO_LOSS result=%d elapsed_ms=%" PRIu64 "\n", (int)r, elapsed_ms());
        fflush(NULL);
        _exit(6);
    }
    CHECK(submit_wait(5000000000ull));
    int pass = w[0] == 0 && w[1] == 0 && w[1001] == 0xA5A5A5A5u && w[2] == 0xA5A5A5A5u && w[255] == 0xA5A5A5A5u;
    printf("VK_OOB_ROBUST_%s near=0x%08x far=0x%08x past_write_word=0x%08x\n", pass ? "PASS" : "FAIL", w[0], w[1], w[1001]);
    vkUnmapMemory(device, memory);
    free_buffer(buffer, memory);
    compute_teardown();
    teardown();
    return !pass;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    t0 = now_ns();
    if (argc == 3 && !strcmp(argv[1], "--seconds")) {   /* the plain smoke test */
        unsigned seconds = 0;
        if (!argv[2][0]) fail("usage: t6040-vk-render --seconds 1..60");
        for (const char *p = argv[2]; *p; ++p) {
            if (*p < '0' || *p > '9' || seconds > 60) fail("seconds must be an integer in 1..60");
            seconds = seconds * 10 + (unsigned)(*p - '0');
        }
        if (!seconds || seconds > 60) fail("seconds must be an integer in 1..60");
        return render(seconds, SIDE, 1, 0);
    }
    unsigned alloc = 0, chunk = 0, seconds = 0, size = 0, every = 0;
    int hang = 0, attended = 0;
    const char *oob = NULL;
    for (int i = 1; i < argc; ++i) {
        const char *a = argv[i], *v = i + 1 < argc ? argv[i + 1] : NULL;
        if (!strcmp(a, "--alloc-mib")) alloc = number(v, 1, 1u << 20, a), ++i;
        else if (!strcmp(a, "--chunk-mib")) chunk = number(v, 1, 1u << 16, a), ++i;
        else if (!strcmp(a, "--seconds")) seconds = number(v, 1, 7200, a), ++i;
        else if (!strcmp(a, "--size")) size = number(v, 16, 8192, a), ++i;
        else if (!strcmp(a, "--verify-every")) every = number(v, 1, 1000000, a), ++i;
        else if (!strcmp(a, "--oob") && v && (!strcmp(v, "robust") || !strcmp(v, "bda"))) oob = v, ++i;
        else if (!strcmp(a, "--hang")) hang = 1;
        else if (!strcmp(a, "--i-am-attended")) attended = 1;
        else fail(USAGE);
    }
    if (!!alloc + !!size + hang + !!oob != 1 || !alloc != !chunk || (every && !size) || (size && !seconds) ||
        ((hang || oob) && seconds)) fail(USAGE);
    if ((hang || oob) && !attended) fail("--hang and --oob are for attended runs only: add --i-am-attended");
    new_mode = 1;
    if (size) return render(seconds, size, every ? every : 60, 256);
    if (alloc) return alloc_mode(alloc, chunk, seconds ? seconds : 60);
    return fault_mode(hang, oob);
}
