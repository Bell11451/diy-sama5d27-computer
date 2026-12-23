#include <stdio.h>
#include <sys/utsname.h>

int main(void)
{
	struct utsname u;

	if (uname(&u) == 0)
		printf("Hello from %s (%s %s)\n", u.nodename, u.sysname, u.machine);
	else
		printf("Hello from SAMA5D27\n");

	return 0;
}
