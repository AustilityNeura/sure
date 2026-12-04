# The memory provider reads its gzip archive in text mode, which truncates it on Windows.
LucideRails.provider = :filesystem if Gem.win_platform?
