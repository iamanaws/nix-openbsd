#include <netdb.h>
#include <stdio.h>
int main(void)
{
    struct addrinfo *res = NULL;
    int error = getaddrinfo("localhost", NULL, NULL, &res);
    if (error) {
        fprintf(stderr, "%s\n", gai_strerror(error));
        return 1;
    }
    freeaddrinfo(res);
    return 0;
}
