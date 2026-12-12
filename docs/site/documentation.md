---
layout: default
title: Documentation
description: Product, security, development and integration documentation for IssueLight.
---

<section class="page-hero shell">
  <p class="eyebrow"><span></span>Documentation</p>
  <h1>Set up monitoring and understand your alerts.</h1>
  <p>Open Settings to add your monitoring source. Choose your provider and sign in, then open the menu bar to see host and service problems. An acknowledgement means someone is working on an issue. Scheduled downtime means the alert is expected.</p>
  <p><a href="{{ '/install.html' | relative_url }}">Install and connect your first source</a> · <a href="{{ '/review.html' | relative_url }}">See the app in pictures</a></p>
  <p>Get IssueLight for <a href="{{ site.opendmg_url }}">macOS on OpenDMG</a>.</p>
  <h2>Technical reference</h2>
</section>

<section class="document-list shell">
  <a href="{{ site.repository }}/blob/main/docs/spec/source-connection.md"><span>Specification</span><strong>Source connection and TLS behavior</strong><p>Endpoints, authentication, trust choices and explicit failure behavior.</p></a>
  <a href="{{ site.repository }}/blob/main/docs/spec/attention-snapshot.md"><span>Specification</span><strong>Attention and refresh model</strong><p>Issue ordering, covered states, stale data and refresh ownership.</p></a>
  <a href="{{ site.repository }}/blob/main/docs/spec/multiple-sources.md"><span>Specification</span><strong>Multiple monitoring sources</strong><p>Independent configuration, refresh and aggregation behavior.</p></a>
  <a href="{{ site.repository }}/blob/main/docs/spec/release-lifecycle.md"><span>Specification</span><strong>Release and update lifecycle</strong><p>Direct downloads, App Store packages and their verification boundaries.</p></a>
  <a href="{{ site.repository }}/blob/main/integration/icinga2/README.md"><span>Integration</span><strong>Real Icinga 2 and Icinga Web lab</strong><p>Authentication, private CA, pinning, mTLS and object deep links.</p></a>
  <a href="{{ site.repository }}/blob/main/integration/thruk/README.md"><span>Integration</span><strong>Real Thruk and Naemon lab</strong><p>Basic and API-key authentication, trust, snapshots and commands against pinned OMD Labs.</p></a>
  <a href="{{ site.repository }}/blob/main/integration/checkmk/README.md"><span>Integration</span><strong>Real Checkmk lab</strong><p>Discovery, snapshots, API-key authentication and commands against pinned Checkmk Community.</p></a>
  <a href="{{ site.repository }}/blob/main/integration/nagioscore/README.md"><span>Integration</span><strong>Real Nagios Core lab</strong><p>Discovery, snapshots, Basic authentication, actions and CSRF against source-built Nagios Core.</p></a>
  <a href="{{ site.repository }}/blob/main/docs/DEVELOPMENT.md"><span>Development</span><strong>Build, test and package IssueLight</strong><p>Local toolchain, coverage ratchet and release-candidate workflow.</p></a>
  <a href="{{ site.repository }}/tree/main/docs/adr"><span>Architecture</span><strong>Recorded decisions</strong><p>Provider boundaries, trust storage, release artifacts and update scope.</p></a>
  <a href="{{ site.repository }}/blob/main/SECURITY.md"><span>Security</span><strong>Report a vulnerability privately</strong><p>Supported reporting channel and disclosure expectations.</p></a>
</section>
