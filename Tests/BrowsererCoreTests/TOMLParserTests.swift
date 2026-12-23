import Foundation
import Testing
@testable import BrowsererCore

@Suite("TOMLParser")
struct TOMLParserTests {
    @Test func parsesCanonicalSample() throws {
        let sample = """
        [general]
        picker_position = "cursor"
        show_menu_bar_icon = true
        strip_tracking_params = true
        unshorten_links = true
        launch_at_login = true

        [hotkeys]
        "com.apple.Safari" = "s"
        "com.google.Chrome::Default" = "c"
        "com.google.Chrome::Profile 1" = "w"
        "app.zen-browser.zen::default-release" = "z"

        [[rules]]
        name = "Slack links -> Work Chrome"
        source_app = "com.tinyspeck.slackmacgap"
        target = "com.google.Chrome::Profile 1"

        [[rules]]
        name = "GitHub -> Work Chrome"
        host = "*.github.com"
        target = "com.google.Chrome::Profile 1"

        [[rules]]
        name = "Zoom -> Native App"
        host = "*.zoom.us"
        path_prefix = "/j/"
        target = "us.zoom.xos"
        """

        let config = try TOMLDecoder().decode(AppConfig.self, from: sample)
        #expect(config.general.pickerPosition == .cursor)
        #expect(config.general.showMenuBarIcon == true)
        #expect(config.general.stripTrackingParams == true)
        #expect(config.general.unshortenLinks == true)
        #expect(config.general.launchAtLogin == true)
        #expect(config.general.forcePickerModifier == .option)
        #expect(config.general.nativeAppHandoff == true)

        #expect(config.hotkeys == [
            "com.apple.Safari": "s",
            "com.google.Chrome::Default": "c",
            "com.google.Chrome::Profile 1": "w",
            "app.zen-browser.zen::default-release": "z",
        ])

        #expect(config.rules.count == 3)
        #expect(config.rules[0] == RoutingRule(
            name: "Slack links -> Work Chrome",
            sourceApp: "com.tinyspeck.slackmacgap",
            target: "com.google.Chrome::Profile 1"
        ))
        #expect(config.rules[1] == RoutingRule(
            name: "GitHub -> Work Chrome",
            host: "*.github.com",
            target: "com.google.Chrome::Profile 1"
        ))
        #expect(config.rules[2] == RoutingRule(
            name: "Zoom -> Native App",
            host: "*.zoom.us",
            pathPrefix: "/j/",
            target: "us.zoom.xos"
        ))
    }

    @Test func parsesAllStringFormsAndEscapes() throws {
        let toml = #"""
        basic = "hello\t\"world\"\n\\path\b\f\r\u0041\U0001F600"
        literal = 'C:\Users\name\file.txt'
        multiline_basic = """
        line 1
        line "2" and ""3""
        end with ""\"
        """
        trimmed = """
        The quick brown \
            fox jumps \

            over the lazy dog."""
        multiline_literal = '''
        raw \n text
        with 'one' and ''two''
        '''
        """#

        let root = try TOMLParser.parse(toml)
        let table = try #require(root.tableValue)
        #expect(table["basic"]?.stringValue == "hello\t\"world\"\n\\path\u{08}\u{0C}\rA\u{1F600}")
        #expect(table["literal"]?.stringValue == #"C:\Users\name\file.txt"#)
        #expect(table["multiline_basic"]?.stringValue == "line 1\nline \"2\" and \"\"3\"\"\nend with \"\"\"\n")
        #expect(table["trimmed"]?.stringValue == "The quick brown fox jumps over the lazy dog.")
        #expect(table["multiline_literal"]?.stringValue == "raw \\n text\nwith 'one' and ''two''\n")
    }

    @Test func parsesTrailingQuotesInMultilineStrings() throws {
        let toml = #"""
        a = """"quoted""""
        b = """""two"""""
        c = ''''lit''''
        d = '''''lit2'''''
        """#

        let table = try #require(try TOMLParser.parse(toml).tableValue)
        #expect(table["a"]?.stringValue == "\"quoted\"")
        #expect(table["b"]?.stringValue == "\"\"two\"\"")
        #expect(table["c"]?.stringValue == "'lit'")
        #expect(table["d"]?.stringValue == "''lit2''")
    }

    @Test func parsesIntegersFloatsBooleansAndDates() throws {
        let toml = """
        dec = 1_000_000
        pos = +42
        neg = -17
        zero = 0
        hex = 0xdead_beef
        oct = 0o755
        bin = 0b1101_0110
        flt = 3.14_15
        exp = 5e+22
        both = -2.5E-3
        pos_inf = +inf
        neg_inf = -inf
        not_num = nan
        t = true
        f = false
        odt = 1979-05-27T07:32:00Z
        odt_space = 1979-05-27 07:32:00-07:00
        ldt = 1979-05-27T07:32:00.999999
        ld = 1979-05-27
        lt = 07:32:00
        """

        let table = try #require(try TOMLParser.parse(toml).tableValue)
        #expect(table["dec"]?.integerValue == 1_000_000)
        #expect(table["pos"]?.integerValue == 42)
        #expect(table["neg"]?.integerValue == -17)
        #expect(table["zero"]?.integerValue == 0)
        #expect(table["hex"]?.integerValue == 0xdeadbeef)
        #expect(table["oct"]?.integerValue == 0o755)
        #expect(table["bin"]?.integerValue == 0b11010110)
        #expect(table["flt"]?.floatValue == 3.1415)
        #expect(table["exp"]?.floatValue == 5e22)
        #expect(table["both"]?.floatValue == -2.5e-3)
        #expect(table["pos_inf"]?.floatValue == .infinity)
        #expect(table["neg_inf"]?.floatValue == -.infinity)
        #expect(table["not_num"]?.floatValue?.isNaN == true)
        #expect(table["t"]?.boolValue == true)
        #expect(table["f"]?.boolValue == false)
        #expect(table["odt"]?.value == .dateTime("1979-05-27T07:32:00Z"))
        #expect(table["odt_space"]?.value == .dateTime("1979-05-27 07:32:00-07:00"))
        #expect(table["ldt"]?.value == .dateTime("1979-05-27T07:32:00.999999"))
        #expect(table["ld"]?.value == .dateTime("1979-05-27"))
        #expect(table["lt"]?.value == .dateTime("07:32:00"))
    }

    @Test func parsesDottedKeysTablesInlineTablesAndArrays() throws {
        let toml = """
        # top comment
        a.b.c = 1
        "quoted.key".'lit' = [
            1, # inline comment
            2,
            3,
        ]
        point = { x = 10, y = 20, nested.z = true }

        [outer.inner]
        flag = true

        [outer]
        super_ok = "yes"

        [[items]]
        name = "one"
        [[items.sub]]
        value = 100
        [[items]]
        name = "two"
        """

        let root = try #require(try TOMLParser.parse(toml).tableValue)
        #expect(root["a"]?.tableValue?["b"]?.tableValue?["c"]?.integerValue == 1)
        #expect(root["quoted.key"]?.tableValue?["lit"]?.arrayValue?.compactMap(\.integerValue) == [1, 2, 3])
        #expect(root["point"]?.tableValue?["nested"]?.tableValue?["z"]?.boolValue == true)
        #expect(root["outer"]?.tableValue?["super_ok"]?.stringValue == "yes")
        #expect(root["outer"]?.tableValue?["inner"]?.tableValue?["flag"]?.boolValue == true)

        let items = try #require(root["items"]?.arrayValue)
        #expect(items.count == 2)
        #expect(items[0].tableValue?["name"]?.stringValue == "one")
        #expect(items[0].tableValue?["sub"]?.arrayValue?.first?.tableValue?["value"]?.integerValue == 100)
        #expect(items[1].tableValue?["name"]?.stringValue == "two")
    }

    @Test func ignoresUnknownKeysWhenDecodingAppConfig() throws {
        let toml = """
        future_top = "ignored"

        [general]
        picker_position = "center"
        unknown_setting = 123

        [extra_section]
        foo = "bar"
        """

        let config = try TOMLDecoder().decode(AppConfig.self, from: toml)
        #expect(config.general.pickerPosition == .center)
        #expect(config.general.showMenuBarIcon == true)
    }

    @Test func rejectsDatesForSchemaFieldsWithLineNumber() {
        let toml = """
        [general]
        picker_position = 2026-01-01
        """

        do {
            _ = try TOMLDecoder().decode(AppConfig.self, from: toml)
            Issue.record("expected ConfigLoadError")
        } catch let error as ConfigLoadError {
            #expect(error.line == 2)
            #expect(error.message.contains("general.picker_position"))
            #expect(error.message.contains("date/time"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func reportsTypeMismatchAndInvalidEnumWithKeyPathAndLine() {
        let badBool = """
        [general]
        picker_position = "cursor"
        show_menu_bar_icon = "yes"
        """
        do {
            _ = try TOMLDecoder().decode(AppConfig.self, from: badBool)
            Issue.record("expected ConfigLoadError")
        } catch let error as ConfigLoadError {
            #expect(error.line == 3)
            #expect(error.message.contains("general.show_menu_bar_icon"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        let badEnum = """
        [general]
        force_picker_modifier = "hyper"
        """
        do {
            _ = try TOMLDecoder().decode(AppConfig.self, from: badEnum)
            Issue.record("expected ConfigLoadError")
        } catch let error as ConfigLoadError {
            #expect(error.line == 2)
            #expect(error.message.contains("general.force_picker_modifier"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        let missingRuleField = """
        [[rules]]
        name = "No target"
        host = "example.com"
        """
        do {
            _ = try TOMLDecoder().decode(AppConfig.self, from: missingRuleField)
            Issue.record("expected ConfigLoadError")
        } catch let error as ConfigLoadError {
            #expect(error.line == 1)
            #expect(error.message.contains("rules[0].target"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func reportsSyntaxAndStructuralErrorsWithLineNumbers() {
        let cases: [(String, Int)] = [
            ("a = 1\na = 2\n", 2), // duplicate key
            ("[a]\nx = 1\n[a]\ny = 2\n", 3), // duplicate table
            ("a = { x = 1 }\n[a.b]\ny = 2\n", 2), // extend inline table
            ("rules = []\n[[rules]]\nname = \"x\"\n", 2), // redefine array as array of tables
            ("key\n", 1), // missing '='
            ("[unclosed\n", 1), // unclosed table header
            ("a = \"unterminated\n", 1), // unterminated basic string
            ("a = 'unterminated\n", 1), // unterminated literal string
            ("a = \"\\q\"\n", 1), // invalid escape
            ("a = \"\\uD800\"\n", 1), // surrogate unicode scalar
            ("a = 01\n", 1), // leading zero
            ("a = 1__0\n", 1), // double underscore
            ("a = 1.\n", 1), // trailing dot in float
            ("a = { x = 1, }\n", 1), // trailing comma in inline table
            ("a = {\n x = 1 }\n", 1), // newline in inline table
            ("a = [1 2]\n", 1), // missing comma in array
            ("a = 1 trailing\n", 1), // trailing content
            ("d = 2026-02-30\n", 1), // invalid calendar date
        ]

        for (source, expectedLine) in cases {
            do {
                _ = try TOMLParser.parse(source)
                Issue.record("expected TOMLError for: \(source)")
            } catch let error as TOMLError {
                #expect(error.line == expectedLine, "source: \(source), got: \(error)")
            } catch {
                Issue.record("unexpected error type for \(source): \(error)")
            }
        }
    }

    @Test func canonicalWriterRoundTripsConfigAndQuotesKeys() throws {
        var config = AppConfig()
        config.general.pickerPosition = .center
        config.general.showMenuBarIcon = false
        config.general.stripTrackingParams = false
        config.general.unshortenLinks = false
        config.general.launchAtLogin = true
        config.general.forcePickerModifier = .function
        config.general.nativeAppHandoff = false
        config.updates = UpdateSettings(checkAutomatically: false, installAutomatically: true)
        config.hotkeys = [
            "com.google.Chrome::Profile 1": "w",
            "com.apple.Safari": "s",
            "plain_key": "p",
        ]
        config.targets.order = ["com.apple.Safari", "com.google.Chrome::Profile 1"]
        config.targets.hidden = ["com.microsoft.edgemac"]
        config.targets.appFolders = ["~/Apps", "/Applications/Custom"]
        config.targets.browserProfiles = true
        config.rules = [
            RoutingRule(
                name: "Slack -> Work",
                sourceApp: "com.tinyspeck.slackmacgap",
                host: "*.github.com",
                pathPrefix: "/org/",
                target: "com.google.Chrome::Profile 1"
            ),
            RoutingRule(name: "Meet", host: "meet.google.com", target: "com.google.Chrome::Default"),
        ]

        let written = TOMLWriter.write(config)
        #expect(written.contains(#""com.google.Chrome::Profile 1" = "w""#))
        #expect(written.contains(#""com.apple.Safari" = "s""#))
        #expect(written.contains(#"plain_key = "p""#))

        // Verify section ordering: [general], [updates], [hotkeys], [targets], [[rules]].
        let genIdx = try #require(written.range(of: "[general]")?.lowerBound)
        let updIdx = try #require(written.range(of: "[updates]")?.lowerBound)
        let hotIdx = try #require(written.range(of: "[hotkeys]")?.lowerBound)
        let tgtIdx = try #require(written.range(of: "[targets]")?.lowerBound)
        let rulIdx = try #require(written.range(of: "[[rules]]")?.lowerBound)
        #expect(genIdx < updIdx && updIdx < hotIdx && hotIdx < tgtIdx && tgtIdx < rulIdx)

        let decoded = try TOMLDecoder().decode(AppConfig.self, from: written)
        #expect(decoded == config)
    }

    @Test func defaultTemplateParsesToDefaults() throws {
        let template = TOMLWriter.defaultTemplate()
        let decoded = try TOMLDecoder().decode(AppConfig.self, from: template)
        #expect(decoded == AppConfig())
        // Ensure every canonical key name is documented in the template.
        for key in [
            "picker_style", "picker_position", "only_selected", "selected", "show_menu_bar_icon", "strip_tracking_params",
            "unshorten_links", "launch_at_login", "force_picker_modifier",
            "native_app_handoff", "check_automatically", "install_automatically",
            "order", "hidden", "app_folders", "browser_profiles",
        ] {
            #expect(template.contains(key))
        }
    }
}
