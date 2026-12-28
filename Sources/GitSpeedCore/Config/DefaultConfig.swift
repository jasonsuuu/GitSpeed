import Foundation

/// 内置默认配置，规则整理自 dev-sidecar 的默认/官方配置。
public enum DefaultConfig {
    public static let defaultBypassDomains: [String] = [
        "localhost",
        "127.0.0.1",
        "*.local",
        "*.cn",
        "*.lan",
        "169.254/16"
    ]

    private static func action(
        redirect: String? = nil,
        proxy: String? = nil,
        sni: String? = nil,
        verifyHost: String? = nil,
        unVerifySsl: Bool? = nil,
        abort: Bool? = nil,
        success: Bool? = nil,
        status: Int? = nil,
        cacheDays: Int? = nil,
        options: Bool? = nil,
        exclusions: [String]? = nil,
        requestReplace: RequestReplaceConfig? = nil,
        desc: String? = nil
    ) -> RuleAction {
        var a = RuleAction()
        a.redirect = redirect
        a.proxy = proxy
        a.sni = sni
        a.verifyHost = verifyHost
        a.unVerifySsl = unVerifySsl
        a.abort = abort
        a.success = success
        a.status = status
        a.cacheDays = cacheDays
        a.options = options
        a.exclusions = exclusions
        a.requestReplace = requestReplace
        a.desc = desc
        return a
    }

    public static let defaultInterceptGroups: [InterceptGroup] = [
        InterceptGroup(domainPattern: "github.com", rules: [
            InterceptRule(
                pathPattern: "^(/[^/]+){2}/releases/download/.*$",
                action: action(redirect: "ghp.ci/https://github.com", desc: "Release 文件加速下载")
            ),
            InterceptRule(
                pathPattern: "^(/[^/]+){2}/archive/.*\\.(zip|tar\\.gz)$",
                action: action(redirect: "ghp.ci/https://github.com", desc: "源码压缩包加速下载")
            ),
            InterceptRule(
                pathPattern: ".*",
                action: action(sni: "baidu.com", desc: "SNI 直连加速")
            )
        ]),
        InterceptGroup(domainPattern: "api.github.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", desc: "API 加速"))
        ]),
        InterceptGroup(domainPattern: "github.githubassets.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", desc: "静态资源加速"))
        ]),
        InterceptGroup(domainPattern: "opengraph.githubassets.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com"))
        ]),
        InterceptGroup(domainPattern: "*.githubusercontent.com", rules: [
            InterceptRule(
                pathPattern: ".*",
                action: action(
                    sni: "baidu.com",
                    requestReplace: RequestReplaceConfig(headers: ["accept-language": "en-US,en;q=0.8"]),
                    desc: "Raw / 头像 / Camo 图片加速"
                )
            )
        ]),
        InterceptGroup(domainPattern: "collector.github.com", rules: [
            InterceptRule(pathPattern: "/github/collect", action: action(success: true, status: 204, desc: "采集请求快速成功")),
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com"))
        ]),
        InterceptGroup(domainPattern: "*.github.io", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com"))
        ]),
        InterceptGroup(domainPattern: "gist.github.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com"))
        ]),
        InterceptGroup(domainPattern: "*.gstatic.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", desc: "Google 静态资源"))
        ]),
        InterceptGroup(domainPattern: "www.gstatic.com", rules: [
            InterceptRule(pathPattern: "/recaptcha/.*", action: action(proxy: "www.recaptcha.net", desc: "reCAPTCHA 国内镜像")),
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", exclusions: ["/recaptcha/.*"]))
        ]),
        InterceptGroup(domainPattern: "ssl.gstatic.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com"))
        ]),
        InterceptGroup(domainPattern: "*.googleapis.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "www.google.cn", unVerifySsl: true, desc: "Google API 加速"))
        ]),
        InterceptGroup(domainPattern: "fonts.googleapis.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(proxy: "fonts.googleapis.cn", desc: "Google Fonts 国内镜像"))
        ]),
        InterceptGroup(domainPattern: "ajax.googleapis.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(proxy: "ajax.proxy.ustclug.org", desc: "Google AJAX 镜像"))
        ]),
        InterceptGroup(domainPattern: "www.google.com", rules: [
            InterceptRule(pathPattern: "/recaptcha/.*", action: action(proxy: "www.recaptcha.net"))
        ]),
        InterceptGroup(domainPattern: "docker.io", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", unVerifySsl: true))
        ]),
        InterceptGroup(domainPattern: "^(registry-1|index)\\.docker\\.io$", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", unVerifySsl: true, desc: "Docker Hub 镜像加速"))
        ]),
        InterceptGroup(domainPattern: "^(cloud|go|goto|id)\\.docker\\.com$", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "goto.docker.com", unVerifySsl: true))
        ]),
        InterceptGroup(domainPattern: "*.huggingface.co", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "huggingface.cn", desc: "HuggingFace 加速"))
        ]),
        InterceptGroup(domainPattern: "cdn.jsdelivr.net", rules: [
            InterceptRule(pathPattern: ".*", action: action(proxy: "fastly.jsdelivr.net", desc: "jsDelivr CDN 加速"))
        ]),
        InterceptGroup(domainPattern: "*.pixiv.org", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", unVerifySsl: true))
        ]),
        InterceptGroup(domainPattern: "*.pximg.net", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", unVerifySsl: true))
        ]),
        InterceptGroup(domainPattern: "*.gravatar.com", rules: [
            InterceptRule(pathPattern: ".*", action: action(sni: "baidu.com", unVerifySsl: true))
        ])
    ]

    public static let defaultDNSConfig = DNSConfig(
        providers: [
            "cf-DoH": DNSProviderConfig(server: "https://1.1.1.1/dns-query"),
            "quad9": DNSProviderConfig(server: "https://9.9.9.9/dns-query"),
            "aliyun": DNSProviderConfig(server: "https://dns.alidns.com/dns-query"),
            "rubyfish": DNSProviderConfig(server: "https://rubyfish.cn/dns-query")
        ],
        mapping: [
            "*docker*": "cf-DoH",
            "*.jetbrains.com": "cf-DoH",
            "*.azureedge.net": "cf-DoH",
            "*.cloudfront.net": "cf-DoH",
            "*.huggingface.co": "cf-DoH",
            "*.pypi.org": "cf-DoH",
            "*.stackoverflow.com": "cf-DoH",
            "*.googleapis.com": "cf-DoH",
            "*.gstatic.com": "cf-DoH",
            "*.google.com": "cf-DoH",
            "*.pixiv.org": "cf-DoH",
            "*.pximg.net": "cf-DoH"
        ],
        preSetIpList: [
            "github.com": [
                "20.200.245.247",
                "20.27.177.113",
                "20.205.243.166",
                "140.82.121.3",
                "4.237.22.38"
            ],
            "gist.github.com": [
                "20.205.243.166",
                "140.82.121.3",
                "20.27.177.113",
                "4.237.22.38"
            ],
            "github.githubassets.com": [
                "185.199.108.154",
                "185.199.109.154",
                "185.199.110.154",
                "185.199.111.154"
            ],
            "*.githubusercontent.com": [
                "185.199.108.133",
                "185.199.109.133",
                "185.199.110.133",
                "185.199.111.133"
            ],
            "github.dev": [
                "20.43.185.14",
                "20.99.227.183",
                "51.137.3.17",
                "52.224.38.193"
            ],
            "*.github.io": [
                "185.199.108.153",
                "185.199.109.153",
                "185.199.110.153",
                "185.199.111.153"
            ],
            "i.pximg.net": [
                "210.140.139.132",
                "210.140.139.137",
                "203.137.29.48",
                "210.140.139.134"
            ]
        ],
        speedTestEnabled: true,
        speedTestTimeoutMs: 1800
    )
}
