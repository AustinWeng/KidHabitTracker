import SwiftUI

// In-app copy of FONTS_LICENSE.md (repo root). Surfaced via Settings →
// 關於與隱私 → 字型授權 to satisfy SIL OFL 1.1 §2: redistributing the .ttf
// binaries inside the .app requires the license text to ship somewhere the
// user can "easily view".
//
// Doodle treatment is deliberately light: ruled paper + carded content.
// The OFL body itself stays in the system font — it's verbatim legal text,
// readability first.
struct FontsLicenseView: View {
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("字型授權")
                            .font(.doodleTitle(26))
                            .foregroundStyle(theme.ink)
                        Text("Font Licenses")
                            .font(.doodleBody(13))
                            .foregroundStyle(theme.inkSoft)
                    }

                    licenseCard(background: theme.cream) {
                        Text("本 App「點點任務」內含以下 Google Fonts 字型，全數依 SIL Open Font License, Version 1.1 (OFL-1.1) 授權散布。")
                            .font(.doodleBody(15))
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    licenseCard(background: theme.paper) {
                        fontEntry(
                            family: "Caveat",
                            copyright: "Copyright 2014 The Caveat Project Authors",
                            source: "https://github.com/cyrealtype/Caveat"
                        )
                        DoodleDashedLine()
                        fontEntry(
                            family: "Fredoka",
                            copyright: "Copyright 2019 The Fredoka Project Authors",
                            source: "https://github.com/hafontia/Fredoka"
                        )
                        DoodleDashedLine()
                        fontEntry(
                            family: "Gaegu",
                            copyright: "Copyright 2010-2014 Eunbin Jeong (Dalgona.), with Reserved Font Name Gaegu",
                            source: "project_h@daum.net"
                        )
                        DoodleDashedLine()
                        fontEntry(
                            family: "Zen Maru Gothic",
                            copyright: "Copyright 2020 The Zen Maru Gothic Project Authors",
                            source: "https://github.com/googlefonts/zen-maru-gothic"
                        )
                    }

                    licenseCard(background: theme.paper) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SIL OPEN FONT LICENSE")
                                .font(.doodleHeadline(18))
                                .foregroundStyle(theme.ink)
                            Text("Version 1.1 - 26 February 2007")
                                .font(.doodleBody(12))
                                .foregroundStyle(theme.inkSoft)
                        }

                        licenseSection(title: "PREAMBLE", body: Self.preamble)
                        licenseSection(title: "DEFINITIONS", body: Self.definitions)
                        licenseSection(title: "PERMISSION & CONDITIONS", body: Self.permissions)
                        licenseSection(title: "TERMINATION", body: Self.termination)
                        licenseSection(title: "DISCLAIMER", body: Self.disclaimer)
                    }
                }
                .padding(20)
            }
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.paper, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("字型授權")
                        .font(.doodleTitle(20))
                        .foregroundStyle(theme.ink)
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: "完成", fill: theme.gold) { dismiss() }
                }
            }
        }
    }

    /// Ink-bordered content card with room for the hard offset shadow.
    private func licenseCard<Content: View>(
        background: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: background)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    private func fontEntry(family: String, copyright: String, source: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(family)
                .font(.doodleHeadline(17))
                .foregroundStyle(theme.ink)
            Text(copyright)
                .font(.callout)
                .foregroundStyle(theme.ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Text(source)
                .font(.caption)
                .foregroundStyle(theme.inkSoft)
                .textSelection(.enabled)
        }
    }

    private func licenseSection(title: String, body text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.doodleHeadline(16))
                .foregroundStyle(theme.ink)
            Text(text)
                .font(.callout)
                .foregroundStyle(theme.ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    // MARK: - OFL 1.1 verbatim text

    private static let preamble = """
The goals of the Open Font License (OFL) are to stimulate worldwide development of collaborative font projects, to support the font creation efforts of academic and linguistic communities, and to provide a free and open framework in which fonts may be shared and improved in partnership with others.

The OFL allows the licensed fonts to be used, studied, modified and redistributed freely as long as they are not sold by themselves. The fonts, including any derivative works, can be bundled, embedded, redistributed and/or sold with any software provided that any reserved names are not used by derivative works. The fonts and derivatives, however, cannot be released under any other type of license. The requirement for fonts to remain under this license does not apply to any document created using the fonts or their derivatives.
"""

    private static let definitions = """
"Font Software" refers to the set of files released by the Copyright Holder(s) under this license and clearly marked as such. This may include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the copyright statement(s).

"Original Version" refers to the collection of Font Software components as distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting, or substituting -- in part or in whole -- any of the components of the Original Version, by changing formats or by porting the Font Software to a new environment.

"Author" refers to any designer, engineer, programmer, technical writer or other person who contributed to the Font Software.
"""

    private static let permissions = """
Permission is hereby granted, free of charge, to any person obtaining a copy of the Font Software, to use, study, copy, merge, embed, modify, redistribute, and sell modified and unmodified copies of the Font Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components, in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled, redistributed and/or sold with any software, provided that each copy contains the above copyright notice and this license. These can be included either as stand-alone text files, human-readable headers or in the appropriate machine-readable metadata fields within text or binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font Name(s) unless explicit written permission is granted by the corresponding Copyright Holder. This restriction only applies to the primary font name as presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font Software shall not be used to promote, endorse or advertise any Modified Version, except to acknowledge the contribution(s) of the Copyright Holder(s) and the Author(s) or with their explicit written permission.

5) The Font Software, modified or unmodified, in part or in whole, must be distributed entirely under this license, and must not be distributed under any other license. The requirement for fonts to remain under this license does not apply to any document created using the Font Software.
"""

    private static let termination = """
This license becomes null and void if any of the above conditions are not met.
"""

    private static let disclaimer = """
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM OTHER DEALINGS IN THE FONT SOFTWARE.
"""
}

#Preview {
    FontsLicenseView()
}
