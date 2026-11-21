import Foundation
import RemoteCore
import Testing
@testable import RemoteDesk

/// Name semantics observed on the live Youku 4.x client (2026-11): cards expose
/// "badge type・meta title" link names, ads carry "广告", and episodes are links
/// named "剧名 第N集" while the active episode only appears in the window title.
private func youkuMapping() throws -> BuiltinAppMapping {
    try #require(BuiltinAppMapping.all.first { $0.target.bundleID == BuiltinAppMapping.youkuBundleID })
}

@Test
func cardCatalogMatchesObservedYoukuNames() throws {
    let mapping = try youkuMapping()
    let page = try #require(mapping.pages.first { $0.videoLinkNamePattern != nil })
    let include = try #require(page.videoLinkNamePattern)
    let exclude = page.videoLinkExcludePattern

    let cards = ["独播 剧・30集全 嫁金钗", "首播 影 蜘蛛侠：崭新之日", "限免中 剧・限免09集 谷雨",
                 "VIP 纪・更新至11-13期 崇祯皇帝", "预告 剧・今日12:00上线 十万狂花入梦来",
                 "短剧 剧・60集全 虚伪的她", "独播 漫・更新至103话 沧元图", "VIP 影 封神第一部：朝歌风云"]
    for name in cards {
        #expect(CardCatalog.isCard(name: name, include: include, exclude: exclude), "should be a card: \(name)")
    }
    // Sidebar navigation, banners, ads, and plain recommendation rows are not browse cards.
    let notCards = ["广告 暗黑十二职业新传奇", "电视剧", "首页", "续费会员", "刷新", "会员特惠",
                    "天涯共此诗", "52集全 人民的名义 TV版", "免费试看 10集全 新生", "免费试看 16集全 胆小鬼"]
    for name in notCards {
        #expect(!CardCatalog.isCard(name: name, include: include, exclude: exclude), "should not be a card: \(name)")
    }
    // The exclude pattern must reject an ad that otherwise carries a card-shaped name.
    #expect(!CardCatalog.isCard(name: "广告 剧・30集全 伪装的卡片", include: include, exclude: exclude))
}

@Test
func cardCatalogDedupKeysSurviveCarouselClones() throws {
    let urlA = URL(string: "https://v.youku.com/video?vid=a")
    let urlB = URL(string: "https://v.youku.com/video?vid=b")
    let name = "独播 剧・30集全 嫁金钗"
    #expect(CardCatalog.dedupKey(name: name, url: urlA) == CardCatalog.dedupKey(name: name, url: urlA))
    #expect(CardCatalog.dedupKey(name: name, url: urlA) != CardCatalog.dedupKey(name: name, url: urlB))
    #expect(CardCatalog.dedupKey(name: name, url: nil) == CardCatalog.dedupKey(name: name, url: nil))
    #expect(CardCatalog.dedupKey(name: name, url: nil) != CardCatalog.dedupKey(name: "另一部", url: nil))
}

@Test
func episodePickerParsesObservedYoukuTexts() throws {
    let mapping = try youkuMapping()
    let page = try #require(mapping.pages.first { $0.episodeLinkNamePattern != nil })
    let pattern = try #require(page.episodeLinkNamePattern)
    #expect(EpisodePicker.episodeNumber(in: "谷雨 第1集 01-电视剧-高清完整正版视频在线观看-优酷", pattern: pattern) == 1)
    #expect(EpisodePicker.episodeNumber(in: "VIP 谷雨 第12集", pattern: pattern) == 12)
    #expect(EpisodePicker.episodeNumber(in: "限免 谷雨 第9集", pattern: pattern) == 9)
    #expect(EpisodePicker.episodeNumber(in: "第 3 集", pattern: pattern) == 3)
    // Recommendation rows count episodes ("30集全") without the 第N集 marker.
    #expect(EpisodePicker.episodeNumber(in: "独播 30集全 人民的名义 TV版", pattern: pattern) == nil)
    #expect(EpisodePicker.episodeNumber(in: "预告 剧・今日12:00上线 十万狂花入梦来", pattern: pattern) == nil)
    #expect(EpisodePicker.episodeNumber(in: "3分钟看完《环太平洋：雷霆再起》简洁版", pattern: pattern) == nil)
}

@Test
func youkuPagesPreferThePlayerAndFallBackToBrowse() throws {
    let mapping = try youkuMapping()
    func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

    let player = try url("client://iku.youku.com/video?vid=abc")
    let home = try url("client://iku.youku.com/ku/webhome")
    let category = try url("client://iku.youku.com/channel/tv")

    let playerPage = try #require(mapping.pages.first { $0.matches(player) })
    #expect(playerPage.episodeLinkNamePattern != nil)
    #expect(playerPage.actions["menu"] == nil)
    // Every non-player Youku page now resolves to the semantic browse page instead of
    // silently degrading to raw arrow keys.
    let browsePage = try #require(mapping.pages.first { $0.matches(home) })
    #expect(mapping.pages.first { $0.matches(category) }?.videoLinkNamePattern != nil)
    #expect(browsePage.videoLinkNamePattern != nil)
    #expect(browsePage.actions["ok-long"] == nil)
    #expect(browsePage.actions["menu"] == .videoNavigation(.nextTitle))

    // The cold-start title fallback only accepts the marketing home prefix; player
    // titles end with "-优酷" and must keep resolving to the player page by URL.
    #expect(browsePage.matchesWindowTitle("优酷-热门独播剧集综艺电影在线观看-为好内容全力以赴"))
    #expect(!browsePage.matchesWindowTitle("谷雨 第1集 01-电视剧-高清完整正版视频在线观看-优酷"))
    #expect(!playerPage.matchesWindowTitle("谷雨 第1集 01-电视剧-高清完整正版视频在线观看-优酷"))

    // Browse keeps swallowing playback gesture slots on content pages.
    #expect(browsePage.controls("ok-long"))
    #expect(browsePage.controls("menu-long"))
    #expect(!browsePage.controls("home"))
}

@Test
func semanticBrowseControlsSlotsWithoutVideoLinkHost() {
    let page = BuiltinAppMapping.Page(host: "example.test", path: "/", pathPrefix: nil, playback: nil, matchAnyPath: true,
                                      fragmentPrefix: nil, windowTitle: nil, titlePrefix: nil,
                                      actions: ["ok": .videoNavigation(.openTitle)],
                                      videoLinkHost: nil, videoLinkPathPrefix: nil,
                                      videoLinkNamePattern: "(剧|影)[・\\s]", videoLinkExcludePattern: nil,
                                      episodeLinkNamePattern: nil)
    #expect(page.controls("ok-long"))
    #expect(!page.controls("menu"))
}

@Test
func mediaPlayPauseRoundTripsAndIsValidAsAPackageDefault() throws {
    let action = try JSONDecoder().decode(AgentAction.self, from: Data("{\"mediaPlayPause\":{}}".utf8))
    #expect(action == .mediaPlayPause)
    #expect(action.isVoiceTrigger == false)
    #expect(action.validPackageDefault)
    #expect(action.validPackageDefault(protocolVersion: 1))
}
