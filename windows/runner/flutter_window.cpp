#include "flutter_window.h"

#include <dwmapi.h>
#include <ole2.h>
#include <shlobj.h>
#include <optional>
#include <string>
#include <thread>
#include <vector>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Data.Pdf.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>

#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

class FileDropSource final : public IDropSource {
 public:
  FileDropSource() : ref_count_(1) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppvObject) override {
    if (!ppvObject) return E_POINTER;
    if (riid == IID_IUnknown || riid == IID_IDropSource) {
      AddRef();
      *ppvObject = static_cast<IDropSource*>(this);
      return S_OK;
    }
    *ppvObject = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&ref_count_));
  }

  ULONG STDMETHODCALLTYPE Release() override {
    LONG count = InterlockedDecrement(&ref_count_);
    if (count == 0) {
      delete this;
      return 0;
    }
    return static_cast<ULONG>(count);
  }

  HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL fEscapePressed,
                                              DWORD grfKeyState) override {
    if (fEscapePressed) return DRAGDROP_S_CANCEL;
    if (!(grfKeyState & MK_LBUTTON)) return DRAGDROP_S_DROP;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD /*dwEffect*/) override {
    return DRAGDROP_S_USEDEFAULTCURSORS;
  }

 private:
  ~FileDropSource() = default;
  LONG ref_count_;
};

class FileDataObject final : public IDataObject {
 public:
  explicit FileDataObject(std::vector<std::wstring> paths)
      : ref_count_(1), paths_(std::move(paths)) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppvObject) override {
    if (!ppvObject) return E_POINTER;
    if (riid == IID_IUnknown || riid == IID_IDataObject) {
      AddRef();
      *ppvObject = static_cast<IDataObject*>(this);
      return S_OK;
    }
    *ppvObject = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&ref_count_));
  }

  ULONG STDMETHODCALLTYPE Release() override {
    LONG count = InterlockedDecrement(&ref_count_);
    if (count == 0) {
      delete this;
      return 0;
    }
    return static_cast<ULONG>(count);
  }

  HRESULT STDMETHODCALLTYPE GetData(FORMATETC* pformatetcIn,
                                    STGMEDIUM* pmedium) override {
    if (!pformatetcIn || !pmedium) return E_INVALIDARG;
    if (pformatetcIn->cfFormat != CF_HDROP ||
        !(pformatetcIn->tymed & TYMED_HGLOBAL)) {
      return DV_E_FORMATETC;
    }
    size_t chars = 1;  // double null terminator
    for (const auto& p : paths_) {
      chars += p.size() + 1;
    }
    size_t total_bytes = sizeof(DROPFILES) + chars * sizeof(wchar_t);
    HGLOBAL hMem = GlobalAlloc(GHND | GMEM_SHARE, total_bytes);
    if (!hMem) return E_OUTOFMEMORY;
    auto* df = static_cast<DROPFILES*>(GlobalLock(hMem));
    if (!df) {
      GlobalFree(hMem);
      return E_OUTOFMEMORY;
    }
    df->pFiles = sizeof(DROPFILES);
    df->pt.x = 0;
    df->pt.y = 0;
    df->fNC = FALSE;
    df->fWide = TRUE;
    auto* dest = reinterpret_cast<wchar_t*>(
        reinterpret_cast<BYTE*>(df) + sizeof(DROPFILES));
    for (const auto& p : paths_) {
      memcpy(dest, p.c_str(), (p.size() + 1) * sizeof(wchar_t));
      dest += p.size() + 1;
    }
    *dest = L'\0';
    GlobalUnlock(hMem);
    pmedium->tymed = TYMED_HGLOBAL;
    pmedium->hGlobal = hMem;
    pmedium->pUnkForRelease = nullptr;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC*, STGMEDIUM*) override {
    return E_NOTIMPL;
  }

  HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC* pformatetc) override {
    if (!pformatetc) return E_INVALIDARG;
    if (pformatetc->cfFormat == CF_HDROP &&
        (pformatetc->tymed & TYMED_HGLOBAL)) {
      return S_OK;
    }
    return DV_E_FORMATETC;
  }

  HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC*,
                                                  FORMATETC* out) override {
    if (out) out->ptd = nullptr;
    return E_NOTIMPL;
  }

  HRESULT STDMETHODCALLTYPE SetData(FORMATETC*, STGMEDIUM*, BOOL) override {
    return E_NOTIMPL;
  }

  HRESULT STDMETHODCALLTYPE EnumFormatEtc(
      DWORD dwDirection, IEnumFORMATETC** ppenumFormatEtc) override {
    if (!ppenumFormatEtc) return E_POINTER;
    if (dwDirection == DATADIR_GET) {
      FORMATETC fmt = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
      return SHCreateStdEnumFmtEtc(1, &fmt, ppenumFormatEtc);
    }
    *ppenumFormatEtc = nullptr;
    return E_NOTIMPL;
  }

  HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC*, DWORD, IAdviseSink*,
                                    DWORD*) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }
  HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }
  HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA**) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }

 private:
  ~FileDataObject() = default;
  LONG ref_count_;
  std::vector<std::wstring> paths_;
};

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                      static_cast<int>(utf8.size()), &out[0], len);
  return out;
}

bool StartNativeFileDrag(const std::vector<std::string>& utf8_paths) {
  std::vector<std::wstring> valid_paths;
  for (const auto& p : utf8_paths) {
    std::wstring w = Utf8ToWide(p);
    if (w.empty()) continue;
    if (GetFileAttributesW(w.c_str()) == INVALID_FILE_ATTRIBUTES) continue;
    valid_paths.push_back(std::move(w));
  }
  if (valid_paths.empty()) return false;

  auto* data_object = new FileDataObject(std::move(valid_paths));
  auto* drop_source = new FileDropSource();
  DWORD effect = DROPEFFECT_NONE;
  HRESULT ole_hr = OleInitialize(nullptr);
  HRESULT drag_hr = DoDragDrop(data_object, drop_source,
                               DROPEFFECT_COPY, &effect);
  if (ole_hr == S_OK || ole_hr == S_FALSE) {
    OleUninitialize();
  }
  drop_source->Release();
  data_object->Release();
  return drag_hr == DRAGDROP_S_DROP || drag_hr == DRAGDROP_S_CANCEL;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  drag_out_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "file_share.drag_out",
          &flutter::StandardMethodCodec::GetInstance());
  drag_out_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "saveFile") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          std::string default_name = "document.pdf";
          if (args != nullptr) {
            auto it_n = args->find(flutter::EncodableValue("fileName"));
            if (it_n != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it_n->second)) {
                default_name = *s;
              }
            }
          }
          std::string saved_path;
          IFileSaveDialog* dlg = nullptr;
          HRESULT hr = CoCreateInstance(
              CLSID_FileSaveDialog, nullptr, CLSCTX_ALL, IID_IFileSaveDialog,
              reinterpret_cast<void**>(&dlg));
          if (SUCCEEDED(hr) && dlg != nullptr) {
            DWORD opts = 0;
            if (SUCCEEDED(dlg->GetOptions(&opts))) {
              opts |= FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT;
              dlg->SetOptions(opts);
            }
            COMDLG_FILTERSPEC spec[] = {
                {L"PDF Documents (*.pdf)", L"*.pdf"},
                {L"All Files (*.*)", L"*.*"},
            };
            dlg->SetFileTypes(2, spec);
            dlg->SetDefaultExtension(L"pdf");
            int wlen = MultiByteToWideChar(
                CP_UTF8, 0, default_name.c_str(), -1, nullptr, 0);
            if (wlen > 0) {
              std::wstring wname(wlen, L'\0');
              MultiByteToWideChar(CP_UTF8, 0, default_name.c_str(), -1,
                                  &wname[0], wlen);
              dlg->SetFileName(wname.c_str());
            }
            if (SUCCEEDED(dlg->Show(GetHandle()))) {
              IShellItem* item = nullptr;
              if (SUCCEEDED(dlg->GetResult(&item)) && item != nullptr) {
                PWSTR wpath = nullptr;
                if (SUCCEEDED(
                        item->GetDisplayName(SIGDN_FILESYSPATH, &wpath)) &&
                    wpath != nullptr) {
                  int u8len = WideCharToMultiByte(
                      CP_UTF8, 0, wpath, -1, nullptr, 0, nullptr, nullptr);
                  if (u8len > 1) {
                    saved_path.assign(u8len - 1, '\0');
                    WideCharToMultiByte(CP_UTF8, 0, wpath, -1, &saved_path[0],
                                        u8len, nullptr, nullptr);
                  }
                  CoTaskMemFree(wpath);
                }
                item->Release();
              }
            }
            dlg->Release();
          }
          result->Success(saved_path.empty()
                              ? flutter::EncodableValue()
                              : flutter::EncodableValue(saved_path));
          return;
        }
        if (call.method_name() == "pickFiles") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          bool allow_multiple = true;
          bool pdf_only = false;
          if (args != nullptr) {
            auto it_m = args->find(flutter::EncodableValue("multiple"));
            if (it_m != args->end()) {
              if (const auto* b = std::get_if<bool>(&it_m->second)) {
                allow_multiple = *b;
              }
            }
            auto it_p = args->find(flutter::EncodableValue("pdfOnly"));
            if (it_p != args->end()) {
              if (const auto* b = std::get_if<bool>(&it_p->second)) {
                pdf_only = *b;
              }
            }
          }
          flutter::EncodableList picked_paths;
          IFileOpenDialog* dlg = nullptr;
          HRESULT hr = CoCreateInstance(
              CLSID_FileOpenDialog, nullptr, CLSCTX_ALL, IID_IFileOpenDialog,
              reinterpret_cast<void**>(&dlg));
          if (SUCCEEDED(hr) && dlg != nullptr) {
            DWORD opts = 0;
            if (SUCCEEDED(dlg->GetOptions(&opts))) {
              opts |= FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST;
              if (allow_multiple) {
                opts |= FOS_ALLOWMULTISELECT;
              }
              dlg->SetOptions(opts);
            }
            if (pdf_only) {
              COMDLG_FILTERSPEC spec[] = {
                  {L"PDF Documents (*.pdf)", L"*.pdf"},
                  {L"All Files (*.*)", L"*.*"},
              };
              dlg->SetFileTypes(2, spec);
              dlg->SetFileTypeIndex(1);
            }
            hr = dlg->Show(GetHandle());
            if (SUCCEEDED(hr)) {
              IShellItemArray* items = nullptr;
              if (SUCCEEDED(dlg->GetResults(&items)) && items != nullptr) {
                DWORD count = 0;
                items->GetCount(&count);
                for (DWORD i = 0; i < count; ++i) {
                  IShellItem* item = nullptr;
                  if (SUCCEEDED(items->GetItemAt(i, &item)) &&
                      item != nullptr) {
                    PWSTR wpath = nullptr;
                    if (SUCCEEDED(
                            item->GetDisplayName(SIGDN_FILESYSPATH, &wpath)) &&
                        wpath != nullptr) {
                      int utf8_len = WideCharToMultiByte(
                          CP_UTF8, 0, wpath, -1, nullptr, 0, nullptr, nullptr);
                      if (utf8_len > 1) {
                        std::string u8(utf8_len - 1, '\0');
                        WideCharToMultiByte(CP_UTF8, 0, wpath, -1, &u8[0],
                                            utf8_len, nullptr, nullptr);
                        picked_paths.push_back(flutter::EncodableValue(u8));
                      }
                      CoTaskMemFree(wpath);
                    }
                    item->Release();
                  }
                }
                items->Release();
              }
            }
            dlg->Release();
          }
          result->Success(flutter::EncodableValue(picked_paths));
          return;
        }
        if (call.method_name() == "renderPdfPages") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          std::string pdf_path;
          std::string password;
          int max_pages = 50;
          if (args != nullptr) {
            auto it_p = args->find(flutter::EncodableValue("path"));
            if (it_p != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it_p->second)) {
                pdf_path = *s;
              }
            }
            auto it_pw = args->find(flutter::EncodableValue("password"));
            if (it_pw != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it_pw->second)) {
                password = *s;
              }
            }
            auto it_mp = args->find(flutter::EncodableValue("maxPages"));
            if (it_mp != args->end()) {
              if (const auto* n = std::get_if<int32_t>(&it_mp->second)) {
                max_pages = *n;
              }
            }
          }
          std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>
              shared_result = std::move(result);
          std::thread([pdf_path, password, max_pages, shared_result]() {
            try {
              winrt::init_apartment(winrt::apartment_type::multi_threaded);
              auto file = winrt::Windows::Storage::StorageFile::
                  GetFileFromPathAsync(winrt::to_hstring(pdf_path)).get();
              auto doc = password.empty()
                  ? winrt::Windows::Data::Pdf::PdfDocument::LoadFromFileAsync(
                        file)
                        .get()
                  : winrt::Windows::Data::Pdf::PdfDocument::LoadFromFileAsync(
                        file, winrt::to_hstring(password))
                        .get();
              uint32_t count = doc.PageCount();
              if (count > static_cast<uint32_t>(max_pages)) {
                count = static_cast<uint32_t>(max_pages);
              }
              flutter::EncodableList pages_out;
              for (uint32_t i = 0; i < count; ++i) {
                auto page = doc.GetPage(i);
                auto size = page.Size();
                winrt::Windows::Data::Pdf::PdfPageRenderOptions opts;
                uint32_t w = static_cast<uint32_t>(size.Width * 1.6f);
                uint32_t h = static_cast<uint32_t>(size.Height * 1.6f);
                if (w < 400) {
                  w = 400;
                }
                if (h < 400) {
                  h = 400;
                }
                opts.DestinationWidth(w);
                winrt::Windows::Storage::Streams::InMemoryRandomAccessStream
                    stream;
                page.RenderToStreamAsync(stream, opts).get();
                uint32_t byte_len = static_cast<uint32_t>(stream.Size());
                stream.Seek(0);
                winrt::Windows::Storage::Streams::DataReader reader(stream);
                reader.LoadAsync(byte_len).get();
                std::vector<uint8_t> png_bytes(byte_len);
                reader.ReadBytes(png_bytes);
                flutter::EncodableMap page_map;
                page_map[flutter::EncodableValue("png")] =
                    flutter::EncodableValue(png_bytes);
                page_map[flutter::EncodableValue("width")] =
                    flutter::EncodableValue(static_cast<int32_t>(w));
                page_map[flutter::EncodableValue("height")] =
                    flutter::EncodableValue(static_cast<int32_t>(h));
                page_map[flutter::EncodableValue("widthPt")] =
                    flutter::EncodableValue(static_cast<double>(size.Width * 0.75f));
                page_map[flutter::EncodableValue("heightPt")] =
                    flutter::EncodableValue(static_cast<double>(size.Height * 0.75f));
                pages_out.push_back(flutter::EncodableValue(page_map));
              }
              shared_result->Success(flutter::EncodableValue(pages_out));
            } catch (const winrt::hresult_error& ex) {
              shared_result->Error(
                  "PDF_RENDER_ERROR", winrt::to_string(ex.message()));
            } catch (...) {
              shared_result->Error(
                  "PDF_RENDER_ERROR", "Failed to render PDF pages.");
            }
          }).detach();
          return;
        }
        if (call.method_name() == "focusWindow") {
          HWND hwnd = GetHandle();
          if (hwnd != nullptr) {
            if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
            SetForegroundWindow(hwnd);
            SetFocus(hwnd);
          }
          HWND child = flutter_controller_ && flutter_controller_->view()
                           ? flutter_controller_->view()->GetNativeWindow()
                           : nullptr;
          if (child != nullptr) {
            SetFocus(child);
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "startFileDrag") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          std::vector<std::string> paths;
          if (args != nullptr) {
            auto it = args->find(flutter::EncodableValue("paths"));
            if (it != args->end()) {
              if (const auto* list =
                      std::get_if<flutter::EncodableList>(&it->second)) {
                for (const auto& item : *list) {
                  if (const auto* s = std::get_if<std::string>(&item)) {
                    paths.push_back(*s);
                  }
                }
              }
            }
          }
          bool ok = StartNativeFileDrag(paths);
          result->Success(flutter::EncodableValue(ok));
          return;
        }
        if (call.method_name() == "setWindowDarkMode") {
          bool dark = false;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("dark"));
            if (it != args->end()) {
              if (const auto* b = std::get_if<bool>(&it->second)) {
                dark = *b;
              }
            }
          }
          HWND hwnd = GetHandle();
          if (hwnd != nullptr) {
            BOOL enable_dark = dark ? TRUE : FALSE;
            DwmSetWindowAttribute(hwnd, 20, &enable_dark, sizeof(enable_dark));
            COLORREF caption = dark ? RGB(15, 18, 24) : 0xFFFFFFFF;
            COLORREF text = dark ? RGB(245, 246, 255) : 0xFFFFFFFF;
            DwmSetWindowAttribute(hwnd, 35, &caption, sizeof(caption));
            DwmSetWindowAttribute(hwnd, 36, &text, sizeof(text));
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
