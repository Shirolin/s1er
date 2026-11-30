#include "esa_verification_window.h"

#include <shlobj.h>
#include <wrl.h>

#pragma warning(push)
#pragma warning(disable : 4458)
#include <WebView2.h>
#pragma warning(pop)

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cwctype>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

constexpr wchar_t kWindowClassName[] = L"S1ER_ESA_VERIFY_WINDOW";
constexpr wchar_t kWindowTitle[] = L"\u5b89\u5168\u9a8c\u8bc1 - Stage1st";
constexpr UINT_PTR kCookieRetryTimerId = 1;
constexpr UINT_PTR kCloseFallbackTimerId = 2;
constexpr UINT kMsgCloseVerified = WM_APP + 1;
constexpr int kMaxCookieRetries = 3;

std::wstring Utf8ToWide(const std::string& input) {
  if (input.empty()) return L"";
  int len = MultiByteToWideChar(CP_UTF8, 0, input.data(),
                                static_cast<int>(input.size()), nullptr, 0);
  if (len <= 0) return L"";
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, input.data(),
                      static_cast<int>(input.size()), out.data(), len);
  return out;
}

std::string WideToUtf8(const wchar_t* input) {
  if (!input || *input == L'\0') return "";
  int len = WideCharToMultiByte(CP_UTF8, 0, input, -1, nullptr, 0, nullptr,
                                nullptr);
  if (len <= 1) return "";
  std::string out(static_cast<size_t>(len - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, input, -1, out.data(), len - 1, nullptr,
                      nullptr);
  return out;
}

std::string ToLowerAscii(std::string value) {
  std::transform(value.begin(), value.end(), value.begin(),
                 [](unsigned char c) {
                   return static_cast<char>(std::tolower(c));
                 });
  return value;
}

bool IsEsaCookieName(const std::string& name) {
  const auto lower = ToLowerAscii(name);
  return lower == "acw_tc" || lower == "cdn_sec_tc" ||
         lower == "acw_sc__v3" || lower.rfind("acw_sc__", 0) == 0;
}

bool IsClearanceCookieName(const std::string& name) {
  const auto lower = ToLowerAscii(name);
  return lower.rfind("acw_sc__", 0) == 0;
}

flutter::EncodableList ExtractEsaCookies(ICoreWebView2CookieList* list,
                                         bool* has_clearance_out) {
  flutter::EncodableList out;
  bool has_clearance = false;
  if (!list) {
    if (has_clearance_out) *has_clearance_out = false;
    return out;
  }

  UINT count = 0;
  list->get_Count(&count);
  for (UINT i = 0; i < count; ++i) {
    ComPtr<ICoreWebView2Cookie> cookie;
    if (FAILED(list->GetValueAtIndex(i, &cookie)) || !cookie) {
      continue;
    }
    LPWSTR wname = nullptr;
    LPWSTR wvalue = nullptr;
    LPWSTR wdomain = nullptr;
    LPWSTR wpath = nullptr;
    cookie->get_Name(&wname);
    cookie->get_Value(&wvalue);
    cookie->get_Domain(&wdomain);
    cookie->get_Path(&wpath);

    std::string name = WideToUtf8(wname);
    std::string value = WideToUtf8(wvalue);
    std::string domain = WideToUtf8(wdomain);
    std::string path = WideToUtf8(wpath);
    if (wname) CoTaskMemFree(wname);
    if (wvalue) CoTaskMemFree(wvalue);
    if (wdomain) CoTaskMemFree(wdomain);
    if (wpath) CoTaskMemFree(wpath);

    if (name.empty() || value.empty() || !IsEsaCookieName(name)) {
      continue;
    }
    if (IsClearanceCookieName(name)) {
      has_clearance = true;
    }

    BOOL is_http_only = TRUE;
    BOOL is_secure = FALSE;
    double expires_sec = -1.0;
    cookie->get_IsHttpOnly(&is_http_only);
    cookie->get_IsSecure(&is_secure);
    cookie->get_Expires(&expires_sec);

    flutter::EncodableMap entry;
    entry[flutter::EncodableValue("name")] = flutter::EncodableValue(name);
    entry[flutter::EncodableValue("value")] = flutter::EncodableValue(value);
    if (!domain.empty()) {
      entry[flutter::EncodableValue("domain")] =
          flutter::EncodableValue(domain);
    }
    entry[flutter::EncodableValue("path")] =
        flutter::EncodableValue(path.empty() ? "/" : path);
    entry[flutter::EncodableValue("httpOnly")] =
        flutter::EncodableValue(is_http_only == TRUE);
    entry[flutter::EncodableValue("secure")] =
        flutter::EncodableValue(is_secure == TRUE);
    if (std::isfinite(expires_sec) && expires_sec > 0.0) {
      entry[flutter::EncodableValue("expiresMs")] = flutter::EncodableValue(
          static_cast<int64_t>(expires_sec * 1000.0));
    }
    out.push_back(flutter::EncodableValue(std::move(entry)));
  }

  if (has_clearance_out) *has_clearance_out = has_clearance;
  return out;
}

bool IsAllowedNavigationUrl(const std::wstring& url) {
  const auto utf8 = ToLowerAscii(WideToUtf8(url.c_str()));
  if (utf8 == "about:blank") return true;

  size_t scheme_pos = utf8.find("://");
  if (scheme_pos == std::string::npos) return false;
  const std::string scheme = utf8.substr(0, scheme_pos);
  if (scheme != "https" && scheme != "http") return false;

  size_t host_start = scheme_pos + 3;
  size_t host_end = utf8.find_first_of(":/?#", host_start);
  std::string host = (host_end == std::string::npos)
                         ? utf8.substr(host_start)
                         : utf8.substr(host_start, host_end - host_start);
  if (host.empty()) return false;

  static const char* const kAllowedHosts[] = {
      "stage1st.com", "saraba1st.com", "alicdn.com", "aliyun.com",
      "aliyuncs.com", "alibaba.com",   "mmstat.com", "tbcdn.cn",
      "geetest.com",
  };
  for (const char* allowed : kAllowedHosts) {
    const std::string allowed_str(allowed);
    if (host == allowed_str) return true;
    const std::string suffix = "." + allowed_str;
    if (host.size() > suffix.size() &&
        host.compare(host.size() - suffix.size(), suffix.size(), suffix) == 0) {
      return true;
    }
  }
  return false;
}

std::wstring GetUserDataFolder() {
  PWSTR local_app_data = nullptr;
  std::wstring folder;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                     &local_app_data)) &&
      local_app_data) {
    std::filesystem::path p(local_app_data);
    p /= L"S1er";
    p /= L"esa_webview2";
    std::error_code ec;
    std::filesystem::create_directories(p, ec);
    folder = p.wstring();
    CoTaskMemFree(local_app_data);
  }
  return folder;
}

class EsaVerificationSession
    : public std::enable_shared_from_this<EsaVerificationSession> {
 public:
  EsaVerificationSession(
      HWND parent_hwnd, std::wstring target_url,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
      : parent_hwnd_(parent_hwnd),
        target_url_(std::move(target_url)),
        result_(std::move(result)) {}

  ~EsaVerificationSession() { CloseWebView(); }

  bool Start() {
    static bool class_registered = false;
    HINSTANCE instance = GetModuleHandle(nullptr);
    if (!class_registered) {
      WNDCLASSEXW wc = {};
      wc.cbSize = sizeof(WNDCLASSEXW);
      wc.lpfnWndProc = WindowProc;
      wc.hInstance = instance;
      wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
      wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
      wc.lpszClassName = kWindowClassName;
      if (!RegisterClassExW(&wc) &&
          GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        FinishWithNull();
        return false;
      }
      class_registered = true;
    }

    int width = 540;
    int height = 680;
    int x = CW_USEDEFAULT;
    int y = CW_USEDEFAULT;
    if (parent_hwnd_ && IsWindow(parent_hwnd_)) {
      RECT parent_rect = {};
      if (GetWindowRect(parent_hwnd_, &parent_rect)) {
        int parent_w = parent_rect.right - parent_rect.left;
        int parent_h = parent_rect.bottom - parent_rect.top;
        x = parent_rect.left + (parent_w - width) / 2;
        y = parent_rect.top + (parent_h - height) / 2;
      }
    }

    // The HWND owns an independent shared_ptr holder until WM_NCDESTROY so
    // active_session can be cleared immediately upon completion/closing without
    // ever risking use-after-free in WindowProc.
    auto* window_ref =
        new std::shared_ptr<EsaVerificationSession>(shared_from_this());
    hwnd_ = CreateWindowExW(
        0, kWindowClassName, kWindowTitle, WS_OVERLAPPEDWINDOW, x, y, width,
        height, parent_hwnd_, nullptr, instance, window_ref);
    if (!hwnd_) {
      if (!window_attached_) {
        delete window_ref;
      }
      FinishWithNull();
      return false;
    }

    ShowWindow(hwnd_, SW_SHOWNORMAL);
    UpdateWindow(hwnd_);
    SetForegroundWindow(hwnd_);

    const std::wstring user_data = GetUserDataFolder();
    const wchar_t* user_data_ptr =
        user_data.empty() ? nullptr : user_data.c_str();

    auto self = shared_from_this();
    HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
        nullptr, user_data_ptr, nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            [self](HRESULT env_hr,
                   ICoreWebView2Environment* env) -> HRESULT {
              if (self->finished_ || self->closing_ || !self->hwnd_ ||
                  !IsWindow(self->hwnd_)) {
                return S_OK;
              }
              if (FAILED(env_hr) || !env) {
                self->RequestAsyncCloseNull();
                return S_OK;
              }
              self->environment_ = env;
              HRESULT ctrl_hr = env->CreateCoreWebView2Controller(
                  self->hwnd_,
                  Callback<
                      ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                      [self](HRESULT hr_ctrl,
                             ICoreWebView2Controller* controller) -> HRESULT {
                        self->OnControllerCreated(hr_ctrl, controller);
                        return S_OK;
                      })
                      .Get());
              if (FAILED(ctrl_hr)) {
                self->RequestAsyncCloseNull();
              }
              return S_OK;
            })
            .Get());

    if (FAILED(hr)) {
      RequestAsyncCloseNull();
      return false;
    }
    return true;
  }

  void BringToFront() {
    if (hwnd_ && IsWindow(hwnd_) && !closing_) {
      ShowWindow(hwnd_, SW_RESTORE);
      SetForegroundWindow(hwnd_);
    }
  }

  // Called when the host FlutterWindow is shutting down: drop the pending
  // MethodResult without invoking it on a tearing-down engine, then destroy
  // the owned WebView2 window immediately.
  void ForceShutdown() {
    finished_ = true;
    closing_ = true;
    result_.reset();
    ReleaseActiveSession();
    CloseWebView();
    if (hwnd_ && IsWindow(hwnd_)) {
      KillTimer(hwnd_, kCookieRetryTimerId);
      KillTimer(hwnd_, kCloseFallbackTimerId);
      DestroyWindow(hwnd_);
    }
  }

  static std::shared_ptr<EsaVerificationSession> active_session;

 private:
  void ReleaseActiveSession() {
    if (active_session.get() == this) {
      active_session.reset();
    }
  }

  void CloseWebView() {
    if (controller_) {
      controller_->Close();
      controller_.Reset();
    }
    webview_.Reset();
    cookie_manager_.Reset();
    environment_.Reset();
  }

  void OnControllerCreated(HRESULT hr, ICoreWebView2Controller* controller) {
    if (finished_ || closing_ || !hwnd_ || !IsWindow(hwnd_)) return;
    if (FAILED(hr) || !controller) {
      RequestAsyncCloseNull();
      return;
    }

    controller_ = controller;
    controller_->get_CoreWebView2(&webview_);
    if (!webview_) {
      RequestAsyncCloseNull();
      return;
    }

    RECT bounds = {};
    GetClientRect(hwnd_, &bounds);
    controller_->put_Bounds(bounds);
    controller_->put_IsVisible(TRUE);

    ComPtr<ICoreWebView2Settings> settings;
    if (SUCCEEDED(webview_->get_Settings(&settings)) && settings) {
      settings->put_IsScriptEnabled(TRUE);
      settings->put_AreDefaultScriptDialogsEnabled(TRUE);
      settings->put_IsWebMessageEnabled(TRUE);
      settings->put_AreDevToolsEnabled(FALSE);
      settings->put_IsStatusBarEnabled(FALSE);
    }

    ComPtr<ICoreWebView2_2> webview2;
    if (SUCCEEDED(webview_.As(&webview2)) && webview2) {
      webview2->get_CookieManager(&cookie_manager_);
    }

    EventRegistrationToken nav_start_token = {};
    webview_->add_NavigationStarting(
        Callback<ICoreWebView2NavigationStartingEventHandler>(
            [](ICoreWebView2*,
               ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
              LPWSTR uri = nullptr;
              if (SUCCEEDED(args->get_Uri(&uri)) && uri) {
                if (!IsAllowedNavigationUrl(std::wstring(uri))) {
                  args->put_Cancel(TRUE);
                }
                CoTaskMemFree(uri);
              }
              return S_OK;
            })
            .Get(),
        &nav_start_token);

    std::weak_ptr<EsaVerificationSession> weak_self = shared_from_this();
    EventRegistrationToken nav_done_token = {};
    webview_->add_NavigationCompleted(
        Callback<ICoreWebView2NavigationCompletedEventHandler>(
            [weak_self](
                ICoreWebView2*,
                ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
              auto self = weak_self.lock();
              if (!self || self->finished_ || self->closing_) return S_OK;
              BOOL success = FALSE;
              args->get_IsSuccess(&success);
              if (success) {
                self->retry_count_ = 0;
                self->CheckIfVerificationPassed();
              }
              return S_OK;
            })
            .Get(),
        &nav_done_token);

    // Clear stale ESA cookies in this isolated WebView2 profile before
    // navigating, without touching the app's PersistCookieJar.
    if (cookie_manager_) {
      cookie_manager_->DeleteAllCookies();
    }

    webview_->Navigate(target_url_.c_str());
  }

  void CheckIfVerificationPassed() {
    if (finished_ || closing_ || !webview_ || !cookie_manager_) return;

    auto self = shared_from_this();
    webview_->ExecuteScript(
        L"typeof window._waf_is_mobile !== 'undefined'",
        Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
            [self](HRESULT hr, LPCWSTR result_json) -> HRESULT {
              if (self->finished_ || self->closing_) return S_OK;
              if (FAILED(hr) || !result_json) return S_OK;
              std::wstring res(result_json);
              if (res == L"true") {
                return S_OK;
              }
              self->ReadAndSubmitCookies();
              return S_OK;
            })
            .Get());
  }

  void ReadAndSubmitCookies() {
    if (finished_ || closing_ || !cookie_manager_) return;

    auto self = shared_from_this();
    cookie_manager_->GetCookies(
        L"https://stage1st.com/2b/",
        Callback<ICoreWebView2GetCookiesCompletedHandler>(
            [self](HRESULT hr, ICoreWebView2CookieList* list) -> HRESULT {
              if (self->finished_) return S_OK;
              if (FAILED(hr) || !list) {
                if (!self->closing_) self->ScheduleRetry();
                return S_OK;
              }

              bool has_clearance = false;
              auto out = ExtractEsaCookies(list, &has_clearance);
              if (has_clearance && !out.empty()) {
                self->FinishWithCookies(std::move(out));
                if (self->hwnd_ && IsWindow(self->hwnd_)) {
                  PostMessageW(self->hwnd_, kMsgCloseVerified, 0, 0);
                }
              } else if (!self->closing_) {
                self->ScheduleRetry();
              }
              return S_OK;
            })
            .Get());
  }

  // On manual close (WM_CLOSE), hide immediately for snappy UX and perform one
  // final async cookie check so a user who closes right after sliding still
  // keeps their newly issued acw_sc__* clearance cookie.
  void HandleManualClose(HWND hwnd) {
    if (finished_ || closing_ || !cookie_manager_) {
      FinishWithNull();
      CloseWebView();
      DestroyWindow(hwnd);
      return;
    }

    closing_ = true;
    ReleaseActiveSession();
    KillTimer(hwnd, kCookieRetryTimerId);
    ShowWindow(hwnd, SW_HIDE);
    SetTimer(hwnd, kCloseFallbackTimerId, 500, nullptr);

    auto self = shared_from_this();
    HRESULT hr = cookie_manager_->GetCookies(
        L"https://stage1st.com/2b/",
        Callback<ICoreWebView2GetCookiesCompletedHandler>(
            [self](HRESULT cb_hr, ICoreWebView2CookieList* list) -> HRESULT {
              if (!self->finished_) {
                bool has_clearance = false;
                auto out = SUCCEEDED(cb_hr)
                               ? ExtractEsaCookies(list, &has_clearance)
                               : flutter::EncodableList();
                if (has_clearance && !out.empty()) {
                  self->FinishWithCookies(std::move(out));
                } else {
                  self->FinishWithNull();
                }
              }
              if (self->hwnd_ && IsWindow(self->hwnd_)) {
                PostMessageW(self->hwnd_, kMsgCloseVerified, 0, 0);
              }
              return S_OK;
            })
            .Get());
    if (FAILED(hr)) {
      FinishWithNull();
      PostMessageW(hwnd, kMsgCloseVerified, 0, 0);
    }
  }

  void ScheduleRetry() {
    if (finished_ || closing_ || !hwnd_ || !IsWindow(hwnd_)) return;
    if (retry_count_ >= kMaxCookieRetries) return;
    retry_count_++;
    SetTimer(hwnd_, kCookieRetryTimerId, 300, nullptr);
  }

  void FinishWithCookies(flutter::EncodableList cookies) {
    if (finished_) return;
    finished_ = true;
    ReleaseActiveSession();
    if (result_) {
      result_->Success(flutter::EncodableValue(std::move(cookies)));
      result_.reset();
    }
  }

  void FinishWithNull() {
    if (finished_) return;
    finished_ = true;
    ReleaseActiveSession();
    if (result_) {
      result_->Success(flutter::EncodableValue());
      result_.reset();
    }
  }

  void RequestAsyncCloseNull() {
    FinishWithNull();
    if (hwnd_ && IsWindow(hwnd_)) {
      PostMessageW(hwnd_, kMsgCloseVerified, 0, 0);
    }
  }

  static LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM wparam,
                                     LPARAM lparam) {
    std::shared_ptr<EsaVerificationSession>* holder = nullptr;
    if (message == WM_NCCREATE) {
      auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
      holder = reinterpret_cast<std::shared_ptr<EsaVerificationSession>*>(
          create->lpCreateParams);
      if (holder && *holder) {
        (*holder)->window_attached_ = true;
      }
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(holder));
    } else {
      holder = reinterpret_cast<std::shared_ptr<EsaVerificationSession>*>(
          GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }

    if (holder && *holder) {
      auto self = *holder;
      switch (message) {
        case WM_SIZE:
          if (self->controller_) {
            RECT bounds = {};
            GetClientRect(hwnd, &bounds);
            self->controller_->put_Bounds(bounds);
          }
          return 0;
        case WM_TIMER:
          if (wparam == kCookieRetryTimerId) {
            KillTimer(hwnd, kCookieRetryTimerId);
            self->CheckIfVerificationPassed();
            return 0;
          }
          if (wparam == kCloseFallbackTimerId) {
            KillTimer(hwnd, kCloseFallbackTimerId);
            self->FinishWithNull();
            self->CloseWebView();
            DestroyWindow(hwnd);
            return 0;
          }
          break;
        case WM_CLOSE:
          self->HandleManualClose(hwnd);
          return 0;
        case kMsgCloseVerified:
          KillTimer(hwnd, kCookieRetryTimerId);
          KillTimer(hwnd, kCloseFallbackTimerId);
          self->FinishWithNull();
          self->CloseWebView();
          DestroyWindow(hwnd);
          return 0;
        case WM_NCDESTROY:
          self->FinishWithNull();
          self->hwnd_ = nullptr;
          SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
          delete holder;
          return 0;
      }
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }

  HWND parent_hwnd_ = nullptr;
  HWND hwnd_ = nullptr;
  std::wstring target_url_;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result_;
  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> webview_;
  ComPtr<ICoreWebView2CookieManager> cookie_manager_;
  bool window_attached_ = false;
  bool finished_ = false;
  bool closing_ = false;
  int retry_count_ = 0;
};

std::shared_ptr<EsaVerificationSession> EsaVerificationSession::active_session;

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
RegisterEsaVerificationChannel(flutter::BinaryMessenger* messenger,
                               HWND parent_hwnd) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "com.s1er/esa_webview",
          &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [parent_hwnd](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        if (call.method_name() != "verify") {
          result->NotImplemented();
          return;
        }

        std::string url = "https://stage1st.com/2b/forum.php?mobile=2";
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          auto it = args->find(flutter::EncodableValue("url"));
          if (it != args->end()) {
            if (const auto* url_str = std::get_if<std::string>(&it->second)) {
              if (!url_str->empty()) {
                url = *url_str;
              }
            }
          }
        }

        if (EsaVerificationSession::active_session) {
          EsaVerificationSession::active_session->BringToFront();
          result->Success(flutter::EncodableValue());
          return;
        }

        auto session = std::make_shared<EsaVerificationSession>(
            parent_hwnd, Utf8ToWide(url), std::move(result));
        EsaVerificationSession::active_session = session;
        if (!session->Start()) {
          if (EsaVerificationSession::active_session == session) {
            EsaVerificationSession::active_session.reset();
          }
        }
      });

  return channel;
}

void ShutdownEsaVerificationWindow() {
  if (auto session = EsaVerificationSession::active_session) {
    session->ForceShutdown();
  }
}
