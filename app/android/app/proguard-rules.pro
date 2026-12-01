# Room creates each generated database class by reflection, through its
# no-argument constructor. WorkManager brings Room 2.6.1, whose own keep rule
# is "-keep class * extends androidx.room.RoomDatabase" with no member clause.
# Since AGP 9 that no longer keeps the constructor
# (android.r8.strictFullModeForKeepRules defaults to true), so the code
# shrinker removes it and the app dies while it starts, when WorkManager opens
# its database. This is the rule Room itself ships from 2.7.
# TEMPORARILY REMOVED to show the start check failing; reverted in the next commit.
