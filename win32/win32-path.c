/*
 * File paths on Windows: what is absolute, the ways MSYS and Cygwin programs
 * write a drive, the home directory and wildcards.
 *
 * tmux keeps paths in UTF-8 with the separators they were given with; both
 * are accepted everywhere.
 */

#include <sys/types.h>

#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include "tmux.h"

#define WIN32_WILDCARDS "*?["

/* Paths found by win32_glob. */
struct win32_glob {
	char	**paths;
	u_int	  n;
};

static int
win32_is_separator(char c)
{
	return (c == '/' || c == '\\');
}

/* Is this a drive letter? The locale does not matter, unlike isalpha(3). */
static int
win32_is_drive(char c)
{
	return ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z'));
}

/*
 * Is this path to be used without the working directory? As well as C:\x,
 * \\server\share\x and \\?\C:\x, that is a path from the root of the current
 * drive (\x or /x) and one from the current directory of a drive (C:x).
 */
int
win32_path_is_absolute(const char *path)
{
	return (win32_is_separator(path[0]) ||
	    (win32_is_drive(path[0]) && path[1] == ':'));
}

/* Find the last separator of either kind, NULL if there is none. */
const char *
win32_path_last_slash(const char *path)
{
	const char	*slash = NULL;

	for (; *path != '\0'; path++) {
		if (win32_is_separator(*path))
			slash = path;
	}
	return (slash);
}

static char
win32_path_fold(char c)
{
	if (c >= 'A' && c <= 'Z')
		return (c + 'a' - 'A');
	return (c == '\\' ? '/' : c);
}

/* Are these the same path, apart from case and the separators used? */
int
win32_path_equal(const char *a, const char *b)
{
	for (; win32_path_fold(*a) == win32_path_fold(*b); a++, b++) {
		if (*a == '\0')
			return (1);
	}
	return (0);
}

/*
 * Copy a path, changing a drive written by an MSYS or Cygwin program (/c/x,
 * /cygdrive/c/x, or C\:/x when the colon has been escaped) to C:/x, and
 * /dev/null to what it is called here.
 */
static char *
win32_path_fix(const char *path)
{
	const char	*rest;
	char		*out, drive;

	if (strcmp(path, "/dev/null") == 0)
		return (xstrdup("\\\\.\\NUL"));
	if (strncmp(path, "/cygdrive/", 10) == 0 && win32_is_drive(path[10]) &&
	    (path[11] == '/' || path[11] == '\0')) {
		drive = path[10];
		rest = path + 11;
	} else if (path[0] == '/' && win32_is_drive(path[1]) &&
	    (path[2] == '/' || path[2] == '\0')) {
		drive = path[1];
		rest = path + 2;
	} else if (win32_is_drive(path[0]) && path[1] == '\\' &&
	    path[2] == ':') {
		drive = path[0];
		rest = path + 3;
	} else
		return (xstrdup(path));

	if (drive >= 'a')
		drive -= 'a' - 'A';
	xasprintf(&out, "%c:%s", drive, *rest == '\0' ? "/" : rest);
	return (out);
}

/* The same, but with only backslashes, for Windows functions and cmd.exe. */
char *
win32_path_from_posix(const char *path)
{
	char	*out, *cp;

	out = win32_path_fix(path);
	for (cp = out; *cp != '\0'; cp++) {
		if (*cp == '/')
			*cp = '\\';
	}
	return (out);
}

/*
 * Copy a path given to a command or option, changing a leading ~ (which only
 * some shells do on Windows) and the drive. It may still be relative.
 */
char *
win32_path_expand(const char *path)
{
	const char	*home;
	char		*out;

	if (path[0] != '~' || !win32_is_separator(path[1]))
		return (win32_path_fix(path));
	if ((home = find_home()) == NULL)
		home = "";
	xasprintf(&out, "%s%s", home, path + 1);
	return (out);
}

static void
win32_glob_add(struct win32_glob *g, char *path)
{
	g->paths = xreallocarray(g->paths, g->n + 1, sizeof *g->paths);
	g->paths[g->n++] = path;
}

static int
win32_glob_cmp(const void *a, const void *b)
{
	return (strcmp(*(char *const *)a, *(char *const *)b));
}

static int
win32_glob_exists(const char *path)
{
	wchar_t	*w;
	DWORD	 attr;

	w = win32_to_wide(path);
	attr = GetFileAttributesW(w);
	free(w);
	return (attr != INVALID_FILE_ATTRIBUTES);
}

/*
 * Expand the first component of pattern in the directory prefix (which is
 * used as it is and ends with a separator unless it is empty), then the rest.
 */
static void
win32_glob_expand(struct win32_glob *g, const char *prefix,
    const char *pattern)
{
	WIN32_FIND_DATAW	 fd;
	HANDLE			 h;
	char			*component, *path, *name;
	wchar_t			*w;
	size_t			 len, end;

	if (*pattern == '\0') {
		if (win32_glob_exists(prefix))
			win32_glob_add(g, xstrdup(prefix));
		return;
	}
	len = strcspn(pattern, "/\\");
	end = len + strspn(pattern + len, "/\\");

	/*
	 * There is no way to escape a wildcard because backslash is a
	 * separator, so a file which has the name given (it may contain
	 * brackets) is used before any that match it.
	 */
	component = xstrndup(pattern, len);
	xasprintf(&path, "%s%s", prefix, component);
	if (strpbrk(component, WIN32_WILDCARDS) == NULL ||
	    win32_glob_exists(path)) {
		free(path);
		xasprintf(&path, "%s%.*s", prefix, (int)end, pattern);
		win32_glob_expand(g, path, pattern + end);
		free(path);
		free(component);
		return;
	}
	free(path);

	xasprintf(&path, "%s*", prefix);
	w = win32_to_wide(path);
	free(path);
	h = FindFirstFileExW(w, FindExInfoBasic, &fd, FindExSearchNameMatch,
	    NULL, 0);
	free(w);
	if (h == INVALID_HANDLE_VALUE) {
		free(component);
		return;
	}
	do {
		if (wcscmp(fd.cFileName, L".") == 0 ||
		    wcscmp(fd.cFileName, L"..") == 0)
			continue;
		if (end != len &&
		    (~fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY))
			continue;
		name = win32_from_wide(fd.cFileName);
		if (fnmatch(component, name, FNM_PERIOD|FNM_CASEFOLD) == 0) {
			xasprintf(&path, "%s%s%.*s", prefix, name,
			    (int)(end - len), pattern + len);
			win32_glob_expand(g, path, pattern + end);
			free(path);
		}
		free(name);
	} while (FindNextFileW(h, &fd));
	FindClose(h);
	free(component);
}

/*
 * Get the files that a path given to a command stands for, sorted by name. A
 * relative path is taken from cwd. Without wildcards the result is one path
 * which may not exist, so that whoever opens it can say why it can't; with
 * them it is only those that do exist, perhaps none.
 */
u_int
win32_glob(const char *cwd, const char *path, char ***paths)
{
	struct win32_glob	 g = { 0 };
	char			*pattern, *prefix, *found;
	const char		*rest;
	size_t			 len;

	pattern = win32_path_fix(path);
	rest = pattern;

	/*
	 * Wildcards are special only in what was given: not in the home or
	 * working directory, nor in what \\?\C:\x starts with.
	 */
	if (rest[0] == '~' && win32_is_separator(rest[1])) {
		prefix = win32_path_expand("~/");
		rest += 2;
	} else if (win32_path_is_absolute(rest)) {
		if (win32_is_drive(rest[0]))
			len = 2;
		else if (win32_is_separator(rest[1]) &&
		    (rest[2] == '?' || rest[2] == '.') &&
		    win32_is_separator(rest[3]))
			len = 4;
		else
			len = 0;
		prefix = xstrndup(rest, len);
		rest += len;
	} else {
		len = strlen(cwd);
		if (len != 0 && win32_is_separator(cwd[len - 1]))
			prefix = xstrdup(cwd);
		else
			xasprintf(&prefix, "%s/", cwd);
	}

	if (strpbrk(rest, WIN32_WILDCARDS) == NULL) {
		xasprintf(&found, "%s%s", prefix, rest);
		win32_glob_add(&g, found);
	} else {
		win32_glob_expand(&g, prefix, rest);
		if (g.n != 0)
			qsort(g.paths, g.n, sizeof *g.paths, win32_glob_cmp);
	}
	free(prefix);
	free(pattern);

	*paths = g.paths;
	return (g.n);
}
