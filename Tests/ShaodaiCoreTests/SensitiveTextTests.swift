import Foundation
import Testing
@testable import ShaodaiCore

/// 全是编的。像密钥的都在运行时拼起来，免得仓库扫描当成真的。
@Suite struct SensitiveTextTests {
    static let fake = String(repeating: "aB3dE5fG7h", count: 5)

    static let withheld: [String] = [
        // 写在配置和命令里的，备用码
        "//registry.npmjs.org/:_authToken=" + fake, "clientSecret: 'abc123def'", "AccessKeySecret: Ab3dEf9h", "SecretAccessKey=Ab3dEf9h", "refresh_token: abc123def456", "mysql -u root -pS3cretPw99 -P3306 app", "mysqldump --password S3cretPw app",
        "sshpass -p letmein ssh a@example.com", "curl -u admin:letmein https://example.com", "curl https://example.com --user 'admin:letmein'", "gh auth login --token abcdefgh", "PIN: 4821", "pass=482913", "login_code=4821", "pin code = 482913",
        "Bqa5ps4z\nj8FLnkpb\nkPBJkSbi\nhQkEHmd7", "1. a1b2c-d3e4f\n2. b1b2c-d3e4f\n3. c1b2c-d3e4f\n4. d1b2c-d3e4f", "1234 5678\n2345 6789\n3456 7890\n4567 8901",
        // 密钥和令牌，单独的、夹在话里的、写在配置里的
        "sk-ant-" + fake, "看这个 sk-proj-" + fake + " 能不能用", "ghp_" + fake, "AKIA" + "ABCDEFGHIJ234567", "LTAI" + "5tAbCdEfGhIjKlMn", "AIza" + fake.prefix(35), "xoxb-" + "1234567890-abcdefghij",
        "eyJhbGciOiJI." + "eyJzdWIiOiIxMjM0." + "abcDEF123_-", "-----BEGIN OPENSSH " + "PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----", "-----BEGIN PGP " + "PRIVATE KEY BLOCK-----", "otpauth://totp/x?issuer=y",
        "OPENAI_API_KEY=abcd-efgh", "export DB_PASSWORD='sunshine'", "\"client_secret\": \"a1b2c3d4\"", "password: sunshine", "Authorization: Bearer " + fake, "Cookie: session=abc; theme=dark",
        "postgres://admin:sunshine@db.example.com/app", "钱包 0x" + String(repeating: "ab12", count: 16),
        // 带登录参数的网址
        "https://example.com/login?token=abcdef123456", "https://a.example.com/f.zip?X-Amz-Signature=abcdef12&X-Amz-Date=1", "https://example.com/back?next=%2Fa%3Faccess_token%3Dabcdef", "https://example.com/reset-password/" + fake,
        "https://oapi.dingtalk.com/robot/send?access_token=abcdef", "https://pan.example.com/s/1abc?pwd=k3x9", "https://example.com/#id_token=abcdef",
        // 写明了的密码
        "密码：sunshine", "WiFi 密码是 hello-2024", "初始密码 abc12345", "密码\n1qaz2wsx", "提取码: k3x9", "パスワードは sunshine", "my password is hunter2", "pwd hunter2",
        // 验证码
        "482913", "4829", "482 913", "G-482913", "【某银行】您的验证码为 482913，5 分钟内有效", "482913 是你的登录验证码，请勿告诉他人", "認証コード：482913", "Your verification code is 482913", "482913 is your Example code", "Your code\n482913", "验证码 A7K9Q2",
        "４８２９１３", "验证码：４８２９１３", "验证码 48\u{200B}2913",
        // 银行卡、证件
        "4111 1111 1111 1111", "4111111111111111", "卡号 6222021234567890123 请查收", "2026 4111 1111 1111 1111 有效期", "3782 822463 10005", "６２２２ ０２１２ ３４５６ ７８９０", "378282246310005",
        "11010519491231002X", "身份证 110105 19491231 002X", "110105491231002", "マイナンバー 1234 5678 9018", "123456789018",
        // 单独一串像密码的
        "Xk9#mPq2vL", "sunshine2024", "xutkib-1wyqxe-Rymhaf", "2c1261f", "f47ac10b-58cc-4372-a567-0e02b2c3d479", String(repeating: "ab12", count: 8), "p@ssword", "JBSW Y3DP EHPK 3PXP", "ABCD1-2EFG3-HIJ4K",
        "zhang@example.com\nXk9#mPq2vL", "zhang@example.com Xk9#mPq2vL", "恢复码\n1a2b3-4c5d6\n7e8f9-0a1b2", "把这串填进去 " + fake,
        // 助记词
        "apple banana cherry dragon eagle forest guitar hammer island jungle kitten lemon", "1. apple 2. banana 3. cherry 4. dragon 5. eagle 6. forest 7. guitar 8. hammer 9. island 10. jungle 11. kitten 12. lemon",
    ]

    static let given: [String] = [
        // 说到这些词，但没有真的写出来
        "mysql -u root -p mydb", "mysql -h localhost -P3306 -u root app", "curl -u admin https://example.com", "gh auth login --token <你的令牌>", "deploy --token $TOKEN", "maxTokens: 4096", "input_tokens=1200", "把 max_tokens=4096 改大一点", "pin 住这条消息", "PIN: 待定",
        "周一开会\n周二写稿\n周三校对\n周四发布", "1200\n1350\n1480\n1520",
        "把提醒时间改到周五下午三点", "選択したテキストを翻訳する", "评审结论：先做本机版，跨设备放到下一期", "swift test --filter ClipStoreTests", "你好", "ok",
        // 聊 AI、聊产品时常见的说法，不能一提到就挡
        "这次用了 1200 个 token，比上次少", "max_tokens: 4096", "The context window is 200000 tokens long", "Token: the basic unit a model reads", "密码管理器该怎么选？", "忘记密码的流程要重做", "Claude Code 2026 年的更新", "密码不能为空",
        "Claude Opus 5.6 和 Sonnet 5.6 怎么选", "claude-opus-5-6", "GPT-4o-mini", "macOS 27", "我们把 iPhone17Pro 的截图放在第二页",
        "2026-12-26 14:30 开会", "发布于 2026 年 12 月", "电话会议改到 15:30", "¥1,299", "3.14159265358979",
        // 网址
        "https://owenshen.top", "https://x.com/someone/status/1998765432109876543", "https://www.xiaohongshu.com/explore/66aabbccddeeff0011223344?xsec_token=ABcdEFgh1234567890abcdEFGH=&xsec_source=pc_feed", "https://github.com/owenshen0907/shaodai/pull/2",
        "https://www.douyin.com/video/7412345678901234567", "https://docs.example.com/d/1A2b3C4d5E6f7G8h9I0jKlMnOpQrStUvWxYz/edit", "http://localhost:3000/@home", "https://example.com/search?q=token&page=2", "看这篇 https://example.com/a?utm_source=x 写得好",
        "someone@example.com", "www.example.com", "~/Documents/notes.md", "/usr/local/bin/python3",
        "第一行\n第二行 iPhone17\nRTX4090\n第四行", "let total = items.count + 1", "This is a sentence with exactly twelve words in it and nothing else",
        "订单号 20261226143000", "978-7-111-12345-6", "4096 8192 16384",
    ]

    @Test(arguments: withheld) func withholds(_ text: String) { #expect(SensitiveText.isSensitive(text)) }
    @Test(arguments: given) func gives(_ text: String) { #expect(!SensitiveText.isSensitive(text)) }

    /// 截图、相机的文件名常带数字和大小写，不能当成密码；名字里真有证件号的还是要挡。
    @Test func fileNamesAreJudgedMoreLoosely() {
        for name in ["IMG_2041.PNG", "Screenshot2026-12-26.png", "report-v2b7.pdf", "20261226.mov"] { #expect(!SensitiveText.isSensitive(name, isFileName: true)) }
        for name in ["11010519491231002X.jpg", "密码：sunshine.txt", "sk-ant-" + Self.fake + ".txt"] { #expect(SensitiveText.isSensitive(name, isFileName: true)) }
    }

    /// 写得刁钻的长文字不能把判断拖住。
    @Test func longTextIsJudgedQuickly() {
        let clock = ContinuousClock()
        for unit in ["a", "1", "1 ", "a1-", "://", "a://a:", "?token", "密码 ", "aB3/", "验证码 ", "password:", "cookie:", "-eyJaaaaaaaaaaaa", "/reset"] {
            let text = String(repeating: unit, count: 40_000 / unit.count)
            #expect(clock.measure { _ = SensitiveText.isSensitive(text) } < .seconds(2), "\(unit)")
        }
    }
}
