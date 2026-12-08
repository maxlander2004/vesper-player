/// Rules for live TV items. Live channels have no duration, no resume point,
/// no autoplay-next and no skip-intro.
bool isLiveItem({required bool itemIsLive, bool episodeIsLive = false}) =>
    itemIsLive || episodeIsLive;

bool shouldSaveProgress(bool isLive) => !isLive;

bool shouldAutoplayNext(bool isLive) => !isLive;

bool showSeekBar(bool isLive) => !isLive;

bool showDuration(bool isLive) => !isLive;
