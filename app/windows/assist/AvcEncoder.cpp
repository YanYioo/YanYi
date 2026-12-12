// Hardware-only Media Foundation encoder. All calls for a session run on the capture thread.
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mferror.h>
#include <mftransform.h>
#include <strmif.h>
#include <codecapi.h>
#include <wrl/client.h>
#include <algorithm>

#include <cstring>
#include <memory>
#include <vector>

using Microsoft::WRL::ComPtr;
namespace {
void check(HRESULT hr) { if (FAILED(hr)) throw hr; }
struct Encoder {
    ComPtr<IMFTransform> transform;
    ComPtr<IMFMediaEventGenerator> events;
    ComPtr<IMFActivate> activation;
    UINT32 width, height, fps;
    DWORD input = 0, output = 0;
    DWORD needInput = 0, haveOutput = 0;
    HANDLE wake = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    // Media Foundation timestamps use 100 ns units. Keep a running timeline
    // when capture cadence changes, including a switch back to a lower rate.
    LONGLONG nextSampleTime = 0;
    std::vector<BYTE> sequence;
    bool com = false, mf = false;

    ~Encoder() {
        if (transform) transform->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
        events.Reset(); transform.Reset();
        if (activation) activation->ShutdownObject();
        activation.Reset();
        if (mf) MFShutdown();
        if (com) CoUninitialize();
        if (wake) CloseHandle(wake);
    }
    void option(ICodecAPI* api, const GUID& id, ULONG value, bool boolean = false) {
        if (!api) return;
        VARIANT v = {};
        if (boolean) { v.vt = VT_BOOL; v.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE; }
        else { v.vt = VT_UI4; v.ulVal = value; }
        api->SetValue(&id, &v); // Optional on some GPU drivers.
    }
    ComPtr<IMFMediaType> media(const GUID& subtype) {
        ComPtr<IMFMediaType> type;
        check(MFCreateMediaType(&type));
        check(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
        check(type->SetGUID(MF_MT_SUBTYPE, subtype));
        check(MFSetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, width, height));
        check(MFSetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, fps, 1));
        check(MFSetAttributeRatio(type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1));
        check(type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive));
        return type;
    }
    void setup(IMFActivate* candidate, UINT32 bitrate) {
        activation = candidate;
        check(activation->ActivateObject(IID_PPV_ARGS(&transform)));
        check(transform.As(&events));
        ComPtr<IMFAttributes> attrs;
        check(transform->GetAttributes(&attrs));
        check(attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE));
        attrs->SetUINT32(MF_LOW_LATENCY, TRUE);
        HRESULT ids = transform->GetStreamIDs(1, &input, 1, &output);
        if (ids != E_NOTIMPL) check(ids);
        ComPtr<ICodecAPI> api;
        transform.As(&api);
        option(api.Get(), CODECAPI_AVLowLatencyMode, TRUE, true);
        option(api.Get(), CODECAPI_AVEncCommonRealTime, TRUE, true);
        option(api.Get(), CODECAPI_AVEncMPVDefaultBPictureCount, 0);
        option(api.Get(), CODECAPI_AVEncMPVGOPSize, fps);
        option(api.Get(), CODECAPI_AVEncCommonRateControlMode, eAVEncCommonRateControlMode_CBR);
        auto out = media(MFVideoFormat_H264);
        check(out->SetUINT32(MF_MT_AVG_BITRATE, bitrate));
        check(out->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Base));
        check(transform->SetOutputType(output, out.Get(), 0));
        auto in = media(MFVideoFormat_NV12);
        in->SetUINT32(MF_MT_DEFAULT_STRIDE, width);
        check(transform->SetInputType(input, in.Get(), 0));
        check(transform->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
        check(transform->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));
        rememberSequence();
    }
    void rememberSequence() {
        ComPtr<IMFMediaType> type;
        if (FAILED(transform->GetOutputCurrentType(output, &type))) return;
        UINT32 size = 0;
        if (FAILED(type->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &size)) || size > 65536) return;
        sequence.resize(size);
        if (FAILED(type->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, sequence.data(), size, nullptr))) sequence.clear();
    }
    void poll() {
        for (;;) {
            ComPtr<IMFMediaEvent> event;
            HRESULT hr = events->GetEvent(MF_EVENT_FLAG_NO_WAIT, &event);
            if (hr == MF_E_NO_EVENTS_AVAILABLE) return;
            check(hr);
            HRESULT status;
            check(event->GetStatus(&status)); check(status);
            MediaEventType type;
            check(event->GetType(&type));
            if (type == METransformNeedInput) ++needInput;
            if (type == METransformHaveOutput) ++haveOutput;
            if (type == MEError) throw E_FAIL;
        }
    }
    void feed(const BYTE* bgra, int stride) {
        const DWORD length = width * height * 3 / 2;
        ComPtr<IMFMediaBuffer> buffer; check(MFCreateMemoryBuffer(length, &buffer));
        BYTE* y; check(buffer->Lock(&y, nullptr, nullptr));
        BYTE* uv = y + width * height;
        // 2x2 chroma subsampling, BT.601 limited range (NV12).
        for (UINT32 row = 0; row < height; row += 2) {
            const BYTE* a = bgra + row * stride;
            const BYTE* b = a + stride;
            for (UINT32 x = 0; x < width; x += 2, a += 8, b += 8) {
                auto luma = [](const BYTE* p) { return BYTE(16 + ((66*p[2] + 129*p[1] + 25*p[0] + 128) >> 8)); };
                y[x] = luma(a); y[x+1] = luma(a+4);
                y[width+x] = luma(b); y[width+x+1] = luma(b+4);
                int r = (a[2]+a[6]+b[2]+b[6]+2)/4;
                int g = (a[1]+a[5]+b[1]+b[5]+2)/4;
                int blue = (a[0]+a[4]+b[0]+b[4]+2)/4;
                uv[x] = BYTE(128 + ((-38*r-74*g+112*blue+128)>>8));
                uv[x+1] = BYTE(128 + ((112*r-94*g-18*blue+128)>>8));
            }
            y += width*2; uv += width;
        }
        check(buffer->Unlock()); check(buffer->SetCurrentLength(length));
        ComPtr<IMFSample> sample;
        check(MFCreateSample(&sample)); check(sample->AddBuffer(buffer.Get()));
        const LONGLONG duration = 10000000LL / fps;
        check(sample->SetSampleTime(nextSampleTime));
        check(sample->SetSampleDuration(duration));
        check(transform->ProcessInput(input, sample.Get(), 0));
        nextSampleTime += duration;
        --needInput;
    }
    int receive(BYTE* dest, DWORD capacity) {
        MFT_OUTPUT_STREAM_INFO info; check(transform->GetOutputStreamInfo(output, &info));
        ComPtr<IMFSample> supplied;
        if (!(info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES))) {
            check(MFCreateSample(&supplied));
            ComPtr<IMFMediaBuffer> buffer;
            check(MFCreateAlignedMemoryBuffer(std::max<DWORD>(info.cbSize, capacity), info.cbAlignment ? info.cbAlignment-1 : 0, &buffer));
            check(supplied->AddBuffer(buffer.Get()));
        }
        MFT_OUTPUT_DATA_BUFFER data = {output, supplied.Get(), 0, nullptr};
        DWORD status = 0;
        HRESULT hr = transform->ProcessOutput(0, 1, &data, &status);
        if (data.pEvents) data.pEvents->Release();
        ComPtr<IMFSample> result;
        if (data.pSample == supplied.Get()) result = supplied;
        else result.Attach(data.pSample);
        --haveOutput;
        if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
            ComPtr<IMFMediaType> type;
            check(transform->GetOutputAvailableType(output, 0, &type));
            check(transform->SetOutputType(output, type.Get(), 0)); rememberSequence(); return 0;
        }
        if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) return 0;
        check(hr); if (!result) return 0;
        ComPtr<IMFMediaBuffer> bytes; check(result->ConvertToContiguousBuffer(&bytes));
        UINT32 key = MFGetAttributeUINT32(result.Get(), MFSampleExtension_CleanPoint, FALSE);
        if (key && sequence.empty()) rememberSequence();
        DWORD prefix = key ? static_cast<DWORD>(sequence.size()) : 0;
        DWORD size; check(bytes->GetCurrentLength(&size));
        if (prefix > capacity || size > capacity-prefix) throw E_FAIL;
        BYTE* ptr; check(bytes->Lock(&ptr, nullptr, nullptr));
        if (prefix) std::memcpy(dest, sequence.data(), prefix);
        std::memcpy(dest+prefix, ptr, size); bytes->Unlock();
        return static_cast<int>(size+prefix);
    }
};
}
extern "C" __declspec(dllexport) void* avc_open(int width, int height, int fps, int bitrate, wchar_t* name, int chars) {
    if (width<2 || height<2 || width>3840 || height>3840 || (width|height)&1 || fps<1 || fps>120 || !name || chars<2) return nullptr;
    try {
        std::unique_ptr<Encoder> e(new Encoder());
        check(CoInitializeEx(nullptr, COINIT_MULTITHREADED)); e->com = true;
        check(MFStartup(MF_VERSION)); e->mf = true;
        e->width=width; e->height=height; e->fps=fps;
        IMFActivate** list = nullptr; UINT32 count = 0;
        MFT_REGISTER_TYPE_INFO in{MFMediaType_Video, MFVideoFormat_NV12}, out{MFMediaType_Video, MFVideoFormat_H264};
        check(MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE|MFT_ENUM_FLAG_SORTANDFILTER, &in, &out, &list, &count));
        bool ready = false;
        for (UINT32 i=0; i<count; ++i) {
            if (!ready) {
                try {
                    e->setup(list[i], bitrate);
                    if (FAILED(list[i]->GetString(MFT_FRIENDLY_NAME_Attribute, name, chars, nullptr))) wcscpy_s(name, chars, L"Hardware MFT");
                    ready = true;
                } catch (...) {
                    e->events.Reset(); e->transform.Reset(); list[i]->ShutdownObject(); e->activation.Reset();
                }
            }
            list[i]->Release();
        }
        CoTaskMemFree(list);
        return ready ? e.release() : nullptr;
    } catch (...) { return nullptr; }
}
// Called on the capture thread. Keep the existing transform and reference
// frames alive. Some encoders only accept a bitrate at initial configuration.
extern "C" __declspec(dllexport) void avc_set_rate(void* handle, int fps, int bitrate) {
    if (!handle || fps < 1 || fps > 120 || bitrate < 1) return;
    auto& e = *static_cast<Encoder*>(handle);
    e.fps = fps;
    ComPtr<ICodecAPI> api;
    if (SUCCEEDED(e.transform.As(&api)) &&
        api->IsModifiable(&CODECAPI_AVEncCommonMeanBitRate) == S_OK) {
        e.option(api.Get(), CODECAPI_AVEncCommonMeanBitRate, bitrate);
    }
}
extern "C" __declspec(dllexport) int avc_encode(void* handle, const BYTE* bgra, int stride, BYTE* output, int capacity) {
    try {
        auto& e = *static_cast<Encoder*>(handle);
        if (stride < static_cast<int>(e.width)*4 || !bgra || !output || capacity<1) return -1;
        e.poll(); if (e.needInput) e.feed(bgra, stride);
        // Most low-delay MFTs signal HaveOutput within a few ms. Limit the wait
        // so drivers requiring startup preroll receive their next input promptly.
        for (int i=0; !e.haveOutput && i<8; ++i) { e.poll(); if (!e.haveOutput) {
            LARGE_INTEGER due; due.QuadPart = -10000;
            if (e.wake && SetWaitableTimer(e.wake, &due, 0, nullptr, nullptr, FALSE)) WaitForSingleObject(e.wake, 5);
            else Sleep(1);
        } }
        return e.haveOutput ? e.receive(output, capacity) : 0;
    } catch (...) { return -1; }
}
extern "C" __declspec(dllexport) void avc_close(void* handle) { delete static_cast<Encoder*>(handle); }
