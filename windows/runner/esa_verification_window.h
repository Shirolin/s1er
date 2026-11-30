#ifndef RUNNER_ESA_VERIFICATION_WINDOW_H_
#define RUNNER_ESA_VERIFICATION_WINDOW_H_

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>

// Registers the "com.s1er/esa_webview" MethodChannel on Windows.
// Uses a plain Win32 HWND + ICoreWebView2Controller with zero CDP
// (no Runtime.enable / Fetch.enable) so Alibaba Cloud ESA human verification
// behaves identically to a normal Microsoft Edge window.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
RegisterEsaVerificationChannel(flutter::BinaryMessenger* messenger,
                               HWND parent_hwnd);

// Safely tears down any open ESA verification window before the Flutter engine
// is destroyed so pending MethodResults never fire against a dead messenger.
void ShutdownEsaVerificationWindow();

#endif  // RUNNER_ESA_VERIFICATION_WINDOW_H_
