#include "esa_verification_window.h"

#include <dwmapi.h>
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

#include "resource.h"

namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr wchar_t kWindowClassName[] = L"S1ER_ESA_VERIFY_WINDOW";
// Title: Security verification - auto-continues after completing slider.
constexpr wchar_t kWindowTitle[] =
    L"\u5b89\u5168\u9a8c\u8bc1 - \u5b8c\u6210\u6ed1\u5757\u540e\u5c06\u81ea"
    L"\u52a8\u7ee7\u7eed";
constexpr UINT_PTR kCookieRetryTimerId = 1;
constexpr UINT_PTR kCloseFallbackTimerId = 2;
constexpr UINT_PTR kRevealFallbackTimerId = 3;
constexpr UINT_PTR kVerifiedCloseTimerId = 4;
constexpr UINT kMsgCloseVerified = WM_APP + 1;
constexpr int kMaxCookieRetries = 3;

enum class NativeUiState {
  kLoading,
  kReady,
  kVerifying,
  kVerified,
  kFailed,
};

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
      HWND parent_hwnd, std::wstring target_url, bool dark_mode,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
      : parent_hwnd_(parent_hwnd),
        target_url_(std::move(target_url)),
        dark_mode_(dark_mode),
        result_(std::move(result)) {}

  ~EsaVerificationSession() { CloseWebView(); }

  bool Start() {
    static bool class_registered = false;
    HINSTANCE instance = GetModuleHandle(nullptr);
    HICON app_icon = LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
    if (!class_registered) {
      WNDCLASSEXW wc = {};
      wc.cbSize = sizeof(WNDCLASSEXW);
      wc.style = CS_HREDRAW | CS_VREDRAW;
      wc.lpfnWndProc = WindowProc;
      wc.hInstance = instance;
      wc.hIcon = app_icon;
      wc.hIconSm = app_icon;
      wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
      wc.hbrBackground = nullptr;
      wc.lpszClassName = kWindowClassName;
      if (!RegisterClassExW(&wc) &&
          GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        FinishWithError("WEBVIEW2_UNAVAILABLE",
                        "Failed to register verification window class");
        return false;
      }
      class_registered = true;
    }

    double scale = 1.0;
    if (HDC screen_dc = GetDC(parent_hwnd_)) {
      int dpi = GetDeviceCaps(screen_dc, LOGPIXELSX);
      if (dpi > 0) {
        scale = static_cast<double>(dpi) / 96.0;
      }
      ReleaseDC(parent_hwnd_, screen_dc);
    }

    int width = static_cast<int>(std::round(480.0 * scale));
    int height = static_cast<int>(std::round(600.0 * scale));
    int x = CW_USEDEFAULT;
    int y = CW_USEDEFAULT;
    HMONITOR monitor = parent_hwnd_ && IsWindow(parent_hwnd_)
                           ? MonitorFromWindow(parent_hwnd_,
                                               MONITOR_DEFAULTTONEAREST)
                           : MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO mi = {};
    mi.cbSize = sizeof(mi);
    if (monitor && GetMonitorInfoW(monitor, &mi)) {
      int max_w = (mi.rcWork.right - mi.rcWork.left) - 48;
      int max_h = (mi.rcWork.bottom - mi.rcWork.top) - 48;
      if (max_w > 320 && width > max_w) width = max_w;
      if (max_h > 360 && height > max_h) height = max_h;
    }
    if (parent_hwnd_ && IsWindow(parent_hwnd_)) {
      RECT parent_rect = {};
      if (GetWindowRect(parent_hwnd_, &parent_rect)) {
        int parent_w = parent_rect.right - parent_rect.left;
        int parent_h = parent_rect.bottom - parent_rect.top;
        x = parent_rect.left + (parent_w - width) / 2;
        y = parent_rect.top + (parent_h - height) / 2;
        if (mi.rcWork.right > mi.rcWork.left) {
          x = std::clamp<int>(x, mi.rcWork.left, mi.rcWork.right - width);
          y = std::clamp<int>(y, mi.rcWork.top, mi.rcWork.bottom - height);
        }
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
      FinishWithError("WEBVIEW2_UNAVAILABLE",
                      "Failed to create verification window");
      return false;
    }

    ApplyWindowAppearance(app_icon);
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
                self->RequestAsyncCloseUnavailable(
                    "WebView2 runtime environment creation failed");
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
                self->RequestAsyncCloseUnavailable(
                    "WebView2 controller creation failed");
              }
              return S_OK;
            })
            .Get());

    if (FAILED(hr)) {
      RequestAsyncCloseUnavailable("WebView2 runtime not available");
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

  void RequestCancel() {
    if (hwnd_ && IsWindow(hwnd_) && !closing_) {
      PostMessageW(hwnd_, WM_CLOSE, 0, 0);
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
      KillAllTimers(hwnd_);
      DestroyWindow(hwnd_);
    }
  }

  static std::shared_ptr<EsaVerificationSession> active_session;

 private:
  void ApplyWindowAppearance(HICON fallback_icon) {
    if (!hwnd_ || !IsWindow(hwnd_)) return;
    BOOL use_dark = dark_mode_ ? TRUE : FALSE;
    DwmSetWindowAttribute(hwnd_, DWMWA_USE_IMMERSIVE_DARK_MODE, &use_dark,
                          sizeof(use_dark));

    // Inherit dynamic runtime icon from parent window if present (e.g., custom
    // app icon theme), falling back to the embedded IDI_APP_ICON.
    HICON big_icon = nullptr;
    HICON small_icon = nullptr;
    if (parent_hwnd_ && IsWindow(parent_hwnd_)) {
      big_icon = reinterpret_cast<HICON>(
          SendMessageW(parent_hwnd_, WM_GETICON, ICON_BIG, 0));
      small_icon = reinterpret_cast<HICON>(
          SendMessageW(parent_hwnd_, WM_GETICON, ICON_SMALL, 0));
    }
    if (!big_icon) big_icon = fallback_icon;
    if (!small_icon) small_icon = big_icon;
    if (big_icon) {
      SendMessageW(hwnd_, WM_SETICON, ICON_BIG,
                   reinterpret_cast<LPARAM>(big_icon));
    }
    if (small_icon) {
      SendMessageW(hwnd_, WM_SETICON, ICON_SMALL,
                   reinterpret_cast<LPARAM>(small_icon));
    }
  }

  void SetUiState(NativeUiState next_state, bool show_webview) {
    ui_state_ = next_state;
    if (controller_) {
      controller_->put_IsVisible(show_webview ? TRUE : FALSE);
    }
    if (hwnd_ && IsWindow(hwnd_)) {
      InvalidateRect(hwnd_, nullptr, TRUE);
    }
  }

  void PaintStatusCanvas(HWND hwnd) {
    PAINTSTRUCT ps = {};
    HDC hdc = BeginPaint(hwnd, &ps);
    if (!hdc) return;

    RECT rc = {};
    GetClientRect(hwnd, &rc);

    const COLORREF bg_color =
        dark_mode_ ? RGB(20, 18, 24) : RGB(243, 237, 247);
    const COLORREF title_color =
        dark_mode_ ? RGB(230, 225, 229) : RGB(29, 27, 32);
    const COLORREF subtitle_color =
        dark_mode_ ? RGB(202, 196, 208) : RGB(73, 69, 79);
    const COLORREF accent_color =
        ui_state_ == NativeUiState::kFailed
            ? (dark_mode_ ? RGB(242, 184, 181) : RGB(179, 38, 30))
            : (dark_mode_ ? RGB(208, 188, 255) : RGB(103, 80, 164));

    HBRUSH bg_brush = CreateSolidBrush(bg_color);
    FillRect(hdc, &rc, bg_brush);
    DeleteObject(bg_brush);

    const wchar_t* title = L"";
    const wchar_t* subtitle = L"";
    switch (ui_state_) {
      case NativeUiState::kLoading:
        // Loading verification page.
        title = L"\u6b63\u5728\u52a0\u8f7d\u5b89\u5168\u9a8c\u8bc1\u2026";
        subtitle =
            L"\u8bf7\u7a0d\u5019\uff0c\u9a8c\u8bc1\u9875\u5c31\u7eea\u540e\u5b8c"
            L"\u6210\u6ed1\u5757\u5373\u53ef";
        break;
      case NativeUiState::kVerifying:
        // Checking verification result.
        title = L"\u6b63\u5728\u786e\u8ba4\u9a8c\u8bc1\u7ed3\u679c\u2026";
        subtitle = L"\u8bf7\u7a0d\u5019\uff0c\u5373\u5c06\u81ea\u52a8\u8fd4\u56de";
        break;
      case NativeUiState::kVerified:
        // Verification passed.
        title = L"\u5b89\u5168\u9a8c\u8bc1\u5df2\u901a\u8fc7";
        subtitle = L"\u6b63\u5728\u8fd4\u56de\u5ba2\u6237\u7aef\u2026";
        break;
      case NativeUiState::kFailed:
        // Verification page failed to load (press F5 to reload).
        title = L"\u9a8c\u8bc1\u9875\u9762\u52a0\u8f7d\u5931\u8d25";
        subtitle =
            L"\u8bf7\u6309 F5 \u91cd\u65b0\u52a0\u8f7d\uff0c\u6216\u5173\u95ed"
            L"\u7a97\u53e3\u540e\u91cd\u8bd5";
        break;
      case NativeUiState::kReady:
        EndPaint(hwnd, &ps);
        return;
    }

    int dpi = GetDeviceCaps(hdc, LOGPIXELSX);
    if (dpi <= 0) dpi = 96;
    const int title_height = -MulDiv(14, dpi, 72);
    const int sub_height = -MulDiv(10, dpi, 72);
    const int gap = MulDiv(10, dpi, 96);
    const int padding_x = MulDiv(28, dpi, 96);
    const int badge_radius = MulDiv(22, dpi, 96);

    int center_x = (rc.left + rc.right) / 2;
    int center_y = (rc.top + rc.bottom) / 2;

    // Draw a subtle status circle indicator above the title.
    int badge_cy = center_y - MulDiv(44, dpi, 96);
    HBRUSH badge_brush = CreateSolidBrush(accent_color);
    HPEN badge_pen = CreatePen(PS_SOLID, 1, accent_color);
    HGDIOBJ old_brush = SelectObject(hdc, badge_brush);
    HGDIOBJ old_pen = SelectObject(hdc, badge_pen);
    Ellipse(hdc, center_x - badge_radius, badge_cy - badge_radius,
            center_x + badge_radius, badge_cy + badge_radius);
    SelectObject(hdc, old_brush);
    SelectObject(hdc, old_pen);
    DeleteObject(badge_brush);
    DeleteObject(badge_pen);

    SetBkMode(hdc, TRANSPARENT);
    HFONT badge_font = CreateFontW(
        -MulDiv(16, dpi, 72), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
        CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    if (badge_font) {
      HGDIOBJ prev = SelectObject(hdc, badge_font);
      SetTextColor(hdc, bg_color);
      RECT badge_rc = {center_x - badge_radius, badge_cy - badge_radius,
                       center_x + badge_radius, badge_cy + badge_radius};
      const wchar_t* glyph = ui_state_ == NativeUiState::kVerified
                                 ? L"\u2713"
                                 : (ui_state_ == NativeUiState::kFailed
                                        ? L"!"
                                        : L"\u2022\u2022\u2022");
      DrawTextW(hdc, glyph, -1, &badge_rc,
                DT_CENTER | DT_VCENTER | DT_SINGLELINE);
      SelectObject(hdc, prev);
      DeleteObject(badge_font);
    }

    HFONT title_font = CreateFontW(
        title_height, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
        CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Microsoft YaHei UI");
    HFONT sub_font = CreateFontW(
        sub_height, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_SWISS, L"Microsoft YaHei UI");

    if (title_font) {
      HGDIOBJ prev = SelectObject(hdc, title_font);
      SetTextColor(hdc, title_color);
      RECT title_rc = {rc.left + padding_x, center_y - MulDiv(6, dpi, 96),
                       rc.right - padding_x, center_y + MulDiv(30, dpi, 96)};
      DrawTextW(hdc, title, -1, &title_rc,
                DT_CENTER | DT_TOP | DT_WORDBREAK);
      SelectObject(hdc, prev);
      DeleteObject(title_font);
    }

    if (sub_font) {
      HGDIOBJ prev = SelectObject(hdc, sub_font);
      SetTextColor(hdc, subtitle_color);
      RECT sub_rc = {rc.left + padding_x, center_y + MulDiv(24, dpi, 96) + gap,
                     rc.right - padding_x, rc.bottom - padding_x};
      DrawTextW(hdc, subtitle, -1, &sub_rc,
                DT_CENTER | DT_TOP | DT_WORDBREAK);
      SelectObject(hdc, prev);
      DeleteObject(sub_font);
    }

    EndPaint(hwnd, &ps);
  }

  static void KillAllTimers(HWND hwnd) {
    KillTimer(hwnd, kCookieRetryTimerId);
    KillTimer(hwnd, kCloseFallbackTimerId);
    KillTimer(hwnd, kRevealFallbackTimerId);
    KillTimer(hwnd, kVerifiedCloseTimerId);
  }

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
      RequestAsyncCloseUnavailable("WebView2 controller initialization failed");
      return;
    }

    controller_ = controller;
    controller_->get_CoreWebView2(&webview_);
    if (!webview_) {
      RequestAsyncCloseUnavailable("CoreWebView2 instance unavailable");
      return;
    }

    RECT bounds = {};
    GetClientRect(hwnd_, &bounds);
    controller_->put_Bounds(bounds);
    // Keep WebView hidden while loading the initial ESA page so the user sees
    // the themed native status canvas instead of a stark white flash.
    controller_->put_IsVisible(FALSE);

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

    std::weak_ptr<EsaVerificationSession> weak_self = shared_from_this();
    EventRegistrationToken nav_start_token = {};
    webview_->add_NavigationStarting(
        Callback<ICoreWebView2NavigationStartingEventHandler>(
            [weak_self](
                ICoreWebView2*,
                ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
              LPWSTR uri = nullptr;
              bool allowed = false;
              if (SUCCEEDED(args->get_Uri(&uri)) && uri) {
                allowed = IsAllowedNavigationUrl(std::wstring(uri));
                if (!allowed) {
                  args->put_Cancel(TRUE);
                }
                CoTaskMemFree(uri);
              }
              if (!allowed) return S_OK;

              auto self = weak_self.lock();
              if (!self || self->finished_ || self->closing_ ||
                  self->verified_pending_) {
                return S_OK;
              }
              if (self->challenge_page_loaded_) {
                // Slider just completed and ESA initiated a post-pass reload:
                // mask the WebView immediately so the mobile forum webpage
                // never flashes, and preemptively read the clearance cookie.
                self->SetUiState(NativeUiState::kVerifying, false);
                self->retry_count_ = 0;
                self->ReadAndSubmitCookies(true);
              }
              return S_OK;
            })
            .Get(),
        &nav_start_token);

    EventRegistrationToken nav_done_token = {};
    webview_->add_NavigationCompleted(
        Callback<ICoreWebView2NavigationCompletedEventHandler>(
            [weak_self](
                ICoreWebView2*,
                ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
              auto self = weak_self.lock();
              if (!self || self->finished_ || self->closing_ ||
                  self->verified_pending_) {
                return S_OK;
              }
              if (self->hwnd_ && IsWindow(self->hwnd_)) {
                KillTimer(self->hwnd_, kRevealFallbackTimerId);
              }
              BOOL success = FALSE;
              args->get_IsSuccess(&success);
              if (!success) {
                COREWEBVIEW2_WEB_ERROR_STATUS err_status =
                    COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
                args->get_WebErrorStatus(&err_status);
                if (err_status ==
                        COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED ||
                    err_status ==
                        COREWEBVIEW2_WEB_ERROR_STATUS_CONNECTION_ABORTED) {
                  return S_OK;
                }
                self->SetUiState(NativeUiState::kFailed, false);
                return S_OK;
              }
              self->retry_count_ = 0;
              self->CheckIfVerificationPassed();
              return S_OK;
            })
            .Get(),
        &nav_done_token);

    // Clear stale ESA cookies in this isolated WebView2 profile before
    // navigating, without touching the app's PersistCookieJar.
    if (cookie_manager_) {
      cookie_manager_->DeleteAllCookies();
    }

    if (hwnd_ && IsWindow(hwnd_)) {
      // Safety fallback: reveal WebView even if subresources delay
      // NavigationCompleted so the slider is never stuck hidden.
      SetTimer(hwnd_, kRevealFallbackTimerId, 2500, nullptr);
    }
    webview_->Navigate(target_url_.c_str());
  }

  void ReloadTarget() {
    if (finished_ || closing_ || verified_pending_ || !webview_) return;
    challenge_page_loaded_ = false;
    SetUiState(NativeUiState::kLoading, false);
    if (hwnd_ && IsWindow(hwnd_)) {
      SetTimer(hwnd_, kRevealFallbackTimerId, 2500, nullptr);
    }
    webview_->Navigate(target_url_.c_str());
  }

  void CheckIfVerificationPassed() {
    if (finished_ || closing_ || verified_pending_ || !webview_ ||
        !cookie_manager_) {
      return;
    }

    auto self = shared_from_this();
    webview_->ExecuteScript(
        L"typeof window._waf_is_mobile !== 'undefined'",
        Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
            [self](HRESULT hr, LPCWSTR result_json) -> HRESULT {
              if (self->finished_ || self->closing_ ||
                  self->verified_pending_) {
                return S_OK;
              }
              if (SUCCEEDED(hr) && result_json &&
                  std::wstring(result_json) == L"true") {
                self->challenge_page_loaded_ = true;
                self->SetUiState(NativeUiState::kReady, true);
                return S_OK;
              }
              self->ReadAndSubmitCookies(false);
              return S_OK;
            })
            .Get());
  }

  void ReadAndSubmitCookies(bool preemptive) {
    if (finished_ || closing_ || verified_pending_ || !cookie_manager_) return;

    auto self = shared_from_this();
    cookie_manager_->GetCookies(
        L"https://stage1st.com/2b/",
        Callback<ICoreWebView2GetCookiesCompletedHandler>(
            [self, preemptive](HRESULT hr,
                               ICoreWebView2CookieList* list) -> HRESULT {
              if (self->finished_ || self->verified_pending_) return S_OK;
              if (FAILED(hr) || !list) {
                if (!self->closing_) self->ScheduleRetry(preemptive);
                return S_OK;
              }

              bool has_clearance = false;
              auto out = ExtractEsaCookies(list, &has_clearance);
              if (has_clearance && !out.empty()) {
                self->BeginVerifiedTransition(std::move(out));
              } else if (!self->closing_) {
                if (!self->ScheduleRetry(preemptive) && !preemptive) {
                  // Exhausted retries without clearance cookie: show the page
                  // so the user is never stranded on a hidden WebView.
                  self->SetUiState(NativeUiState::kReady, true);
                }
              }
              return S_OK;
            })
            .Get());
  }

  void BeginVerifiedTransition(flutter::EncodableList cookies) {
    if (finished_ || verified_pending_) return;
    verified_pending_ = true;
    pending_verified_cookies_ = std::move(cookies);
    if (webview_) {
      webview_->Stop();
    }
    SetUiState(NativeUiState::kVerified, false);
    if (hwnd_ && IsWindow(hwnd_)) {
      KillTimer(hwnd_, kCookieRetryTimerId);
      KillTimer(hwnd_, kRevealFallbackTimerId);
      SetTimer(hwnd_, kVerifiedCloseTimerId, 260, nullptr);
    } else {
      FinishWithCookies(std::move(pending_verified_cookies_));
    }
  }

  // On manual close (WM_CLOSE), hide immediately for snappy UX and perform one
  // final async cookie check so a user who closes right after sliding still
  // keeps their newly issued acw_sc__* clearance cookie.
  void HandleManualClose(HWND hwnd) {
    if (verified_pending_) {
      KillAllTimers(hwnd);
      FinishWithCookies(std::move(pending_verified_cookies_));
      CloseWebView();
      DestroyWindow(hwnd);
      return;
    }
    if (finished_ || closing_ || !cookie_manager_) {
      FinishWithNull();
      CloseWebView();
      DestroyWindow(hwnd);
      return;
    }

    closing_ = true;
    ReleaseActiveSession();
    KillTimer(hwnd, kCookieRetryTimerId);
    KillTimer(hwnd, kRevealFallbackTimerId);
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

  bool ScheduleRetry(bool preemptive) {
    if (finished_ || closing_ || verified_pending_ || !hwnd_ ||
        !IsWindow(hwnd_)) {
      return false;
    }
    if (retry_count_ >= kMaxCookieRetries) return false;
    retry_count_++;
    retry_preemptive_ = preemptive;
    SetTimer(hwnd_, kCookieRetryTimerId, preemptive ? 120 : 300, nullptr);
    return true;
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

  void FinishWithError(const std::string& code, const std::string& message) {
    if (finished_) return;
    finished_ = true;
    ReleaseActiveSession();
    if (result_) {
      result_->Error(code, message);
      result_.reset();
    }
  }

  void RequestAsyncCloseUnavailable(const std::string& message) {
    FinishWithError("WEBVIEW2_UNAVAILABLE", message);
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
        case WM_ERASEBKGND:
          return 1;
        case WM_PAINT:
          self->PaintStatusCanvas(hwnd);
          return 0;
        case WM_KEYDOWN:
          if (wparam == VK_F5 && self->ui_state_ == NativeUiState::kFailed) {
            self->ReloadTarget();
            return 0;
          }
          break;
        case WM_SIZE:
          if (self->controller_) {
            RECT bounds = {};
            GetClientRect(hwnd, &bounds);
            self->controller_->put_Bounds(bounds);
          }
          InvalidateRect(hwnd, nullptr, FALSE);
          return 0;
        case WM_TIMER:
          if (wparam == kCookieRetryTimerId) {
            KillTimer(hwnd, kCookieRetryTimerId);
            if (self->retry_preemptive_) {
              self->ReadAndSubmitCookies(true);
            } else {
              self->CheckIfVerificationPassed();
            }
            return 0;
          }
          if (wparam == kRevealFallbackTimerId) {
            KillTimer(hwnd, kRevealFallbackTimerId);
            if (self->ui_state_ == NativeUiState::kLoading &&
                !self->verified_pending_ && !self->closing_) {
              self->SetUiState(NativeUiState::kReady, true);
            }
            return 0;
          }
          if (wparam == kVerifiedCloseTimerId) {
            KillTimer(hwnd, kVerifiedCloseTimerId);
            self->FinishWithCookies(std::move(self->pending_verified_cookies_));
            self->CloseWebView();
            DestroyWindow(hwnd);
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
          KillAllTimers(hwnd);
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
  bool dark_mode_ = false;
  NativeUiState ui_state_ = NativeUiState::kLoading;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result_;
  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> webview_;
  ComPtr<ICoreWebView2CookieManager> cookie_manager_;
  flutter::EncodableList pending_verified_cookies_;
  bool window_attached_ = false;
  bool challenge_page_loaded_ = false;
  bool verified_pending_ = false;
  bool retry_preemptive_ = false;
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
        if (call.method_name() == "bringToFront") {
          if (EsaVerificationSession::active_session) {
            EsaVerificationSession::active_session->BringToFront();
          }
          result->Success();
          return;
        }
        if (call.method_name() == "cancel") {
          if (EsaVerificationSession::active_session) {
            EsaVerificationSession::active_session->RequestCancel();
          }
          result->Success();
          return;
        }
        if (call.method_name() != "verify") {
          result->NotImplemented();
          return;
        }

        std::string url = "https://stage1st.com/2b/forum.php?mobile=2";
        bool dark_mode = false;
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
          auto dark_it = args->find(flutter::EncodableValue("darkMode"));
          if (dark_it != args->end()) {
            if (const auto* dark_val = std::get_if<bool>(&dark_it->second)) {
              dark_mode = *dark_val;
            }
          }
        }

        if (EsaVerificationSession::active_session) {
          EsaVerificationSession::active_session->BringToFront();
          result->Success(flutter::EncodableValue());
          return;
        }

        auto session = std::make_shared<EsaVerificationSession>(
            parent_hwnd, Utf8ToWide(url), dark_mode, std::move(result));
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
