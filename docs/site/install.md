---
layout: default
title: Download IssueLight
description: Get IssueLight for macOS.
---

<header class="shell">
  <h1>Download IssueLight</h1>
  <div class="actions">
    <a class="button" href="{{ site.repository }}/releases/latest">{% include distribution-icon.html channel="github" %} GitHub</a>
    <a id="opendmg" class="button secondary" href="{{ site.opendmg_url }}">{% include distribution-icon.html channel="opendmg" %} OpenDMG</a>
  </div>
</header>

<section class="shell" id="homebrew">
  <h2>{% include distribution-icon.html channel="homebrew" %} Homebrew <small>macOS 14+</small></h2>
  <pre><code>brew install --cask yunabraska/tap/issuelight</code></pre>
  <details>
    <summary>Homebrew not working? Fix an old tap or formula</summary>
    <p>Use <code>--cask</code> on Mac, not <code>--formula</code>. Check your tap:</p>
    <pre><code>brew tap-info yunabraska/tap</code></pre>
    <p><strong>From</strong> points to an old folder? Switch to the <a href="https://github.com/YunaBraska/homebrew-tap">public tap</a> below. Already using it? Run only <code>brew update</code>.</p>
    <pre><code>brew tap --custom-remote yunabraska/tap https://github.com/YunaBraska/homebrew-tap.git
brew update</code></pre>
    <p>Untrusted tap? If you trust this app, allow just its cask:</p>
    <pre><code>brew trust --cask yunabraska/tap/issuelight</code></pre>
    <p>Retry the install command above.</p>
  </details>
</section>
