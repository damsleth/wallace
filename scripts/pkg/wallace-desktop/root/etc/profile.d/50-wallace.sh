# The same as /usr/lib/environment.d/50-wallace.conf. Flatpak's flatpak.sh, which comes after this, sets the variable in every
# login shell, and niri-session gives that to the whole desktop: without this the launcher shows the hidden programs again.
export XDG_DATA_DIRS=${XDG_DATA_DIRS:-/usr/share/wallace/hidden:/usr/local/share:/usr/share}
