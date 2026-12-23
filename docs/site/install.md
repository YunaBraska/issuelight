---
layout: default
title: Install IssueLight
description: Install IssueLight on macOS with Homebrew or a signed download.
planned_channels: [apple-store]
---

<section class="page-hero shell">
  <p class="eyebrow"><span></span>Install IssueLight</p>
  <h1>Install IssueLight on your Mac.</h1>
  <p>IssueLight supports macOS 14 and later. Install it with Homebrew or download the signed app directly.</p>
</section>

<section class="shell" id="homebrew">
  <h2>{% include distribution-icon.html channel="homebrew" %} Homebrew for macOS</h2>
  <pre><code>brew install --cask yunabraska/tap/issuelight</code></pre>
  <p>Can’t find the app? <a href="https://github.com/YunaBraska/homebrew-tap#homebrew-cannot-find-the-app">Check which package list Homebrew uses</a>.</p>
</section>

<section id="opendmg" class="shell">
  <h2>{% include distribution-icon.html channel="opendmg" %} OpenDMG for macOS</h2>
  <p>Use OpenDMG on macOS 14 or later to install IssueLight from its official GitHub release.</p>
  <p><a class="button" href="{{ site.opendmg_url }}">View IssueLight on OpenDMG</a></p>
</section>

<section class="steps shell">
  <article><span>01</span><div><h2>{% include distribution-icon.html channel="github" %} GitHub download</h2><p>Download the universal DMG or ZIP and move IssueLight to Applications. Gatekeeper verifies the notarized app when you first open it.</p><a class="button" href="{{ site.repository }}/releases/latest">Download latest release</a></div></article>
  <article><span>02</span><div><h2>Connect a monitoring source</h2><p>Open IssueLight from the menu bar and add an Icinga 2, Thruk, Checkmk or Nagios Core source. Credentials stay in your macOS Keychain.</p></div></article>
  <article><span>03</span><div><h2>Build from source when contributing</h2><pre><code>git clone https://github.com/YunaBraska/issuelight.git
cd issuelight
xcodegen generate --spec IssueLight/project.yml</code></pre></div></article>
  <article><span>04</span><div><h2>Run the verified local checks</h2><pre><code>swift test --package-path Packages/IssueLightCore
xcodebuild test \
  -project IssueLight/IssueLight.xcodeproj \
  -scheme IssueLight \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO</code></pre></div></article>
  <article><span>05</span><div><h2>Open the native app</h2><p>Open <code>IssueLight/IssueLight.xcodeproj</code> in Xcode and run the <code>IssueLight</code> scheme. A development build is not a notarized distribution package.</p></div></article>
</section>

{% include distribution-plans.html class="shell" %}
