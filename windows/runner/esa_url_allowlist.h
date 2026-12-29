#ifndef RUNNER_ESA_URL_ALLOWLIST_H_
#define RUNNER_ESA_URL_ALLOWLIST_H_

#include <cstdint>
#include <string>
#include <string_view>

namespace s1er {

namespace detail {

inline char ToLowerAsciiChar(char c) {
  if (c >= 'A' && c <= 'Z') {
    return static_cast<char>(c - 'A' + 'a');
  }
  return c;
}

inline bool EqualsIgnoreCaseAscii(std::string_view a, std::string_view b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); ++i) {
    if (ToLowerAsciiChar(a[i]) != ToLowerAsciiChar(b[i])) {
      return false;
    }
  }
  return true;
}

inline bool IsValidDnsHostname(std::string_view host) {
  if (host.empty()) return false;
  // Reject leading or trailing dots.
  if (host.front() == '.' || host.back() == '.') return false;

  size_t label_start = 0;
  for (size_t i = 0; i <= host.size(); ++i) {
    if (i == host.size() || host[i] == '.') {
      size_t label_len = i - label_start;
      // Reject empty labels (consecutive dots).
      if (label_len == 0) return false;
      // DNS labels cannot begin or end with '-'.
      if (host[label_start] == '-' || host[i - 1] == '-') return false;
      label_start = i + 1;
      continue;
    }
    const char c = host[i];
    const bool is_lower_alpha = (c >= 'a' && c <= 'z');
    const bool is_digit = (c >= '0' && c <= '9');
    if (!is_lower_alpha && !is_digit && c != '-') {
      return false;
    }
  }
  return true;
}

inline bool IsValidPort(std::string_view port) {
  if (port.empty()) return false;
  uint32_t value = 0;
  for (char c : port) {
    if (c < '0' || c > '9') return false;
    value = value * 10u + static_cast<uint32_t>(c - '0');
    if (value > 65535u) return false;
  }
  return value >= 1u;
}

inline bool IsAllowedEsaHttpUrl(std::string_view url) {
  if (url.empty()) return false;

  // Reject any ASCII control characters (including NUL, TAB, LF, CR) so
  // WHATWG URL preprocessing cannot strip characters to alter authority parsing.
  for (char c : url) {
    const unsigned char uc = static_cast<unsigned char>(c);
    if (uc <= 0x1Fu || uc == 0x7Fu) {
      return false;
    }
  }

  const size_t scheme_pos = url.find("://");
  if (scheme_pos == std::string_view::npos) return false;

  const std::string_view scheme = url.substr(0, scheme_pos);
  if (!EqualsIgnoreCaseAscii(scheme, "https") &&
      !EqualsIgnoreCaseAscii(scheme, "http")) {
    return false;
  }

  const size_t authority_start = scheme_pos + 3;
  // Slice up to '/', '?', or '#' (intentionally not '\\' so any backslash in
  // the authority is caught and rejected below).
  const size_t authority_end = url.find_first_of("/?#", authority_start);
  const std::string_view authority =
      (authority_end == std::string_view::npos)
          ? url.substr(authority_start)
          : url.substr(authority_start, authority_end - authority_start);

  if (authority.empty()) return false;

  // Reject userinfo ('@'), backslashes ('\\'), and spaces in the authority.
  if (authority.find_first_of("@\\ ") != std::string_view::npos) {
    return false;
  }

  std::string_view raw_host = authority;
  const size_t colon_pos = authority.find(':');
  if (colon_pos != std::string_view::npos) {
    // Reject multiple colons (e.g. malformed port or IPv6 literals).
    if (authority.find(':', colon_pos + 1) != std::string_view::npos) {
      return false;
    }
    raw_host = authority.substr(0, colon_pos);
    const std::string_view port = authority.substr(colon_pos + 1);
    if (!IsValidPort(port)) return false;
  }

  if (raw_host.empty()) return false;

  std::string host;
  host.reserve(raw_host.size());
  for (char c : raw_host) {
    host.push_back(ToLowerAsciiChar(c));
  }

  if (!IsValidDnsHostname(host)) return false;

  static constexpr std::string_view kAllowedHosts[] = {
      "stage1st.com", "saraba1st.com", "alicdn.com", "aliyun.com",
      "aliyuncs.com", "alibaba.com",   "mmstat.com", "tbcdn.cn",
      "geetest.com",
  };
  for (std::string_view allowed : kAllowedHosts) {
    if (host == allowed) return true;
    if (host.size() > allowed.size() + 1 &&
        host[host.size() - allowed.size() - 1] == '.' &&
        host.compare(host.size() - allowed.size(), allowed.size(),
                     allowed.data(), allowed.size()) == 0) {
      return true;
    }
  }
  return false;
}

}  // namespace detail

// Returns true if |url| is allowed for main-frame navigation in the Windows
// ESA verification WebView2 window. Permits "about:blank" for initial blank
// document loads as well as http/https URLs whose authority resolves strictly
// to one of the allowlisted ESA/Stage1st domains (or their subdomains).
inline bool IsAllowedEsaNavigationUrl(std::string_view url) {
  if (detail::EqualsIgnoreCaseAscii(url, "about:blank")) {
    return true;
  }
  return detail::IsAllowedEsaHttpUrl(url);
}

// Returns true if |url| is allowed as the initial target URL passed to the
// Windows ESA verification MethodChannel ("verify"). Unlike navigation
// filtering, "about:blank" is not a valid initial verification target.
inline bool IsAllowedEsaInitialUrl(std::string_view url) {
  return detail::IsAllowedEsaHttpUrl(url);
}

}  // namespace s1er

#endif  // RUNNER_ESA_URL_ALLOWLIST_H_
