# Vesper Player audit (v0.5.36 base)

Screens checked: Home, Search, Global Search, Detail, Episode list, Player, Downloads, Library, Settings, Module manager, Live.

Findings:
- Search hid slow modules and delayed cards while checking stream availability. Fixed in v0.5.36.
- itemHasStream allowed only 6 s; raised to 20 s.
- Tubi Home returns no rows because its anonymous-token browse_list call fails from this network (MISSING_TOKEN / 404 on feed ids); Vesper then shows an empty Home. No silent crash found.
- Module connect/search/detail/stream were exercised with max-modules check.cjs and flow.cjs. Many video modules return streams; anikoto, justanime, moviedb, movy, xstream streams answer HTTP 403 from this environment, so they are flagged as not playable here. anime/live modules correctly return 0 results for film titles.

Module matrix (connects/search/details/stream/plays): alpha-movies yes/yes/yes/none/no; anikoto yes/no/n-a/n-a/no; anime-sama yes/no/n-a/n-a/no; animeav1 yes/no/n-a/n-a/no; animeheaven yes/no/n-a/n-a/no; animeworld yes/no/n-a/n-a/no; dw-live yes/no/n-a/n-a/no; documentaryarea yes/no/n-a/n-a/no; dramacool yes/no/n-a/n-a/no; dramafun yes/no/n-a/n-a/no; justanime yes/yes/yes/403/no; meowtv yes/yes/yes/none/no; moviedb yes/yes/yes/403/no; moviezz yes/yes/yes/200/yes; movy yes/yes/yes/403/no; plaviohd yes/yes/yes/200/yes; public-sports-live yes/no/n-a/n-a/no; public-tv-live yes/no/n-a/n-a/no; raptor yes/yes/yes/200/yes; shahiid yes/no/n-a/n-a/no; toontales yes/no/n-a/n-a/no; tubi yes/no/n-a/n-a/no; world-tv-live yes/no/n-a/n-a/no; xstream yes/yes/yes/403/no; yastream yes/no/n-a/n-a/no.

Tubi Home cause: Tubi discoveryHome returns an empty sections list when its token/browse call fails; Vesper accepts that as an empty feed and shows nothing.

Fixes made: slow-module visibility and background stream filtering; longer itemHasStream timeout; audit report added.

Still needs a real phone: module playback matrix, Tubi region/token behavior, timings, and the 200-with-no-file download edge case.