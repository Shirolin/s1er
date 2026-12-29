#include "esa_url_allowlist.h"

#include <iostream>
#include <string>
#include <vector>

namespace {

struct TestCase {
  std::string url;
  bool expected_nav;
  bool expected_initial;
  const char* label;
};

int RunTests() {
  const std::vector<TestCase> cases = {
      // Allowed navigation & initial URLs
      {"https://stage1st.com/2b/forum.php?mobile=2", true, true,
       "default stage1st verification URL"},
      {"http://stage1st.com/2b/forum.php", true, true, "http stage1st URL"},
      {"HTTPS://STAGE1ST.COM/2b/forum.php?mobile=2", true, true,
       "uppercase scheme and host"},
      {"https://stage1st.com", true, true, "bare host without path"},
      {"https://stage1st.com?mobile=2", true, true, "host followed by query"},
      {"https://stage1st.com#top", true, true, "host followed by fragment"},
      {"https://stage1st.com:443/2b/forum.php", true, true,
       "explicit valid port"},
      {"https://bbs.stage1st.com/2b/forum.php", true, true,
       "stage1st subdomain"},
      {"https://www.saraba1st.com/2b/", true, true, "saraba1st subdomain"},
      {"https://o.alicdn.com/captcha-frontend/aliyunCaptcha/AliyunCaptcha.js",
       true, true, "alicdn subdomain"},
      {"https://captcha.aliyun.com/verify", true, true, "aliyun subdomain"},
      {"https://cf.aliyuncs.com/check", true, true, "aliyuncs subdomain"},
      {"https://login.alibaba.com/verify", true, true, "alibaba subdomain"},
      {"https://gm.mmstat.com/log", true, true, "mmstat subdomain"},
      {"https://assets.tbcdn.cn/foo.js", true, true, "tbcdn subdomain"},
      {"https://static.geetest.com/v4/gt4.js", true, true, "geetest subdomain"},
      {"https://stage1st.com/2b/forum.php?next=user@example.com&p=a\\b", true,
       true, "at-sign and backslash in query are allowed"},

      // about:blank allowed for navigation, rejected as initial verify target
      {"about:blank", true, false, "about:blank lowercase"},
      {"ABOUT:BLANK", true, false, "about:blank uppercase"},
      {"about:blank?x=1", false, false, "about:blank with query rejected"},

      // Userinfo (@) bypass attempts
      {"https://stage1st.com:x@untrusted.example/marker", false, false,
       "userinfo with colon and non-numeric password"},
      {"https://sub.saraba1st.com:1@untrusted.example/marker", false, false,
       "userinfo with subdomain and numeric password"},
      {"https://stage1st.com@untrusted.example/marker", false, false,
       "userinfo without colon"},
      {"https://user:pass@stage1st.com/2b/forum.php", false, false,
       "userinfo targeting allowlisted host"},
      {"https://@stage1st.com/2b/forum.php", false, false, "empty userinfo"},

      // Backslash (\) authority bypass attempts
      {"https://untrusted.example\\.stage1st.com/marker", false, false,
       "backslash before dot-allowlisted suffix"},
      {"https://stage1st.com\\.untrusted.example/marker", false, false,
       "backslash after allowlisted prefix"},
      {"https://stage1st.com\\@untrusted.example/marker", false, false,
       "backslash and at-sign in authority"},
      {"https://stage1st.com\\2b/forum.php", false, false,
       "backslash terminating authority"},

      // Malformed hostnames
      {"https://stage1st.com./2b/", false, false, "trailing dot in host"},
      {"https://.stage1st.com/2b/", false, false, "leading dot in host"},
      {"https://sub..stage1st.com/2b/", false, false, "consecutive dots"},
      {"https://-sub.stage1st.com/2b/", false, false,
       "label starting with hyphen"},
      {"https://sub-.stage1st.com/2b/", false, false,
       "label ending with hyphen"},
      {"https:///stage1st.com/2b/", false, false, "empty host"},
      {"https://stage1st.com%2euntrusted.example/", false, false,
       "percent-encoded character in host"},
      {"https://stage1st.com /2b/", false, false, "space in authority"},

      // Invalid ports
      {"https://stage1st.com:abc/2b/", false, false, "non-numeric port"},
      {"https://stage1st.com:0/2b/", false, false, "zero port"},
      {"https://stage1st.com:65536/2b/", false, false, "out-of-range port"},
      {"https://stage1st.com:999999999999/2b/", false, false,
       "overflowing port"},
      {"https://stage1st.com:/2b/", false, false, "empty port after colon"},
      {"https://stage1st.com:80:443/2b/", false, false, "multiple colons"},

      // Non-allowlisted domains and schemes
      {"https://untrusted.example/", false, false, "untrusted domain"},
      {"https://evil-stage1st.com/2b/", false, false, "lookalike prefix"},
      {"https://stage1st.com.evil.org/2b/", false, false, "lookalike suffix"},
      {"javascript:alert(1)", false, false, "javascript scheme"},
      {"file:///etc/passwd", false, false, "file scheme"},
      {"ftp://stage1st.com/file", false, false, "ftp scheme"},
      {"data:text/html,<h1>hi</h1>", false, false, "data scheme"},
      {"", false, false, "empty string"},

      // Control character smuggling
      {"https://stage1st.com\t@untrusted.example/", false, false,
       "tab in authority"},
      {"https://stage1st.com\n/2b/", false, false, "newline in URL"},
      {"https://stage1st.com\r/2b/", false, false, "carriage return in URL"},
      {std::string("https://stage1st.com\0@untrusted.example/", 39), false,
       false, "embedded NUL byte"},
  };

  int failures = 0;
  for (const auto& tc : cases) {
    const bool got_nav = s1er::IsAllowedEsaNavigationUrl(tc.url);
    if (got_nav != tc.expected_nav) {
      std::cerr << "FAIL [nav] (" << tc.label << "): url=\"" << tc.url
                << "\" expected=" << tc.expected_nav << " got=" << got_nav
                << "\n";
      ++failures;
    }
    const bool got_init = s1er::IsAllowedEsaInitialUrl(tc.url);
    if (got_init != tc.expected_initial) {
      std::cerr << "FAIL [initial] (" << tc.label << "): url=\"" << tc.url
                << "\" expected=" << tc.expected_initial << " got=" << got_init
                << "\n";
      ++failures;
    }
  }

  if (failures == 0) {
    std::cout << "PASS: all " << cases.size()
              << " ESA URL allowlist test cases passed.\n";
  }
  return failures == 0 ? 0 : 1;
}

}  // namespace

int main() { return RunTests(); }
