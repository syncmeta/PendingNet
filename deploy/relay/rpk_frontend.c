/* RFC 7250 TLS ingress for HTTP/2, forwarding to the existing Envoy on the same host. */
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static const unsigned char h2_alpn[] = {2, 'h', '2'};

static int select_h2(SSL *ssl, const unsigned char **out, unsigned char *length,
                     const unsigned char *offered, unsigned int offered_length, void *argument)
{
    (void)ssl;
    (void)argument;
    unsigned char *chosen = NULL;
    if (SSL_select_next_proto(&chosen, length, h2_alpn, sizeof(h2_alpn),
                              offered, offered_length) != OPENSSL_NPN_NEGOTIATED)
        return SSL_TLSEXT_ERR_ALERT_FATAL;
    *out = chosen;
    return SSL_TLSEXT_ERR_OK;
}

static int negotiated_h2(SSL *connection)
{
    const unsigned char *protocol;
    unsigned int length;
    SSL_get0_alpn_selected(connection, &protocol, &length);
    return length == 2 && protocol[0] == 'h' && protocol[1] == '2';
}

static int timeout_socket(int fd)
{
    const struct timeval timeout = {8, 0};
    return setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) == 0 &&
           setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) == 0;
}

static int nonblocking(int fd)
{
    int flags = fcntl(fd, F_GETFL, 0);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static int local_backend(const char *ip, struct sockaddr_in *address)
{
    if (inet_pton(AF_INET, ip, &address->sin_addr) != 1)
        return 0;
    if (address->sin_addr.s_addr == htonl(0x7f000001u))
        return 1;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0)
        return 0;
    int found = 0;
    for (struct ifaddrs *item = interfaces; item; item = item->ifa_next) {
        if (item->ifa_addr && item->ifa_addr->sa_family == AF_INET &&
            ((struct sockaddr_in *)item->ifa_addr)->sin_addr.s_addr == address->sin_addr.s_addr) {
            found = 1;
            break;
        }
    }
    freeifaddrs(interfaces);
    return found;
}

static int backend_context(SSL_CTX *context, const char *certificate)
{
    FILE *stream = fopen(certificate, "r");
    if (!stream)
        return 0;
    X509 *leaf = PEM_read_X509(stream, NULL, NULL, NULL);
    fclose(stream);
    if (!leaf)
        return 0;
    /* The first PEM certificate is the exact leaf from Envoy's local
       credential. No DNS lookup or public CA trust store is used here. */
    X509_STORE *trust = SSL_CTX_get_cert_store(context);
    int ok = X509_STORE_add_cert(trust, leaf) == 1 &&
             X509_STORE_set_flags(trust, X509_V_FLAG_PARTIAL_CHAIN) == 1;
    X509_free(leaf);
    SSL_CTX_set_verify(context, SSL_VERIFY_PEER, NULL);
    return ok && SSL_CTX_set_alpn_protos(context, h2_alpn, sizeof(h2_alpn)) == 0;
}

struct buffer {
    unsigned char data[16384];
    size_t offset, length;
    short read_wait, write_wait;
};

static short wait_for(SSL *connection, int result)
{
    switch (SSL_get_error(connection, result)) {
    case SSL_ERROR_WANT_READ: return POLLIN;
    case SSL_ERROR_WANT_WRITE: return POLLOUT;
    default: return 0;
    }
}

static int relay(SSL *front, SSL *back)
{
    SSL *peers[] = {front, back};
    struct buffer pipe[2] = {
        {.read_wait = POLLIN, .write_wait = POLLOUT},
        {.read_wait = POLLIN, .write_wait = POLLOUT}
    };
    struct pollfd sockets[2] = {
        {.fd = SSL_get_fd(front)},
        {.fd = SSL_get_fd(back)}
    };
    for (;;) {
        int pending = 0;
        for (int i = 0; i < 2; i++) {
            sockets[i].events = 0;
            if (pipe[i].length == 0) {
                sockets[i].events |= pipe[i].read_wait;
                pending |= pipe[i].read_wait == POLLIN && SSL_pending(peers[i]) > 0;
            }
            if (pipe[1 - i].length)
                sockets[i].events |= pipe[1 - i].write_wait;
        }
        int ready = poll(sockets, 2, pending ? 0 : 330000);
        if (ready < 0 && errno == EINTR)
            continue;
        if (ready < 0 || (ready == 0 && !pending))
            return 0;
        for (int i = 0; i < 2; i++) {
            struct buffer *in = &pipe[i], *out = &pipe[1 - i];
            short events = sockets[i].revents;
            if (out->length && (events & out->write_wait)) {
                size_t transferred = 0;
                int status = SSL_write_ex(peers[i], out->data + out->offset, out->length, &transferred);
                if (status == 1) {
                    out->offset += transferred;
                    out->length -= transferred;
                    out->write_wait = POLLOUT;
                } else if ((out->write_wait = wait_for(peers[i], status)) == 0) {
                    return 0;
                }
            }
            if (!in->length && !((out->length) && out->write_wait == POLLIN) &&
                ((events & in->read_wait) || (in->read_wait == POLLIN && SSL_pending(peers[i]) > 0))) {
                size_t transferred = 0;
                int status = SSL_read_ex(peers[i], in->data, sizeof(in->data), &transferred);
                if (status == 1) {
                    in->offset = 0;
                    in->length = transferred;
                    in->read_wait = POLLIN;
                } else if ((in->read_wait = wait_for(peers[i], status)) == 0) {
                    return 0;
                }
            }
            if (events & (POLLERR | POLLHUP | POLLNVAL))
                return 0;
        }
    }
}

int main(int argc, char **argv)
{
    if (argc != 4)
        return 2;
    signal(SIGPIPE, SIG_IGN);

    SSL_CTX *server = SSL_CTX_new(TLS_server_method());
    SSL_CTX *client = SSL_CTX_new(TLS_client_method());
    SSL *front = NULL, *back = NULL;
    int backend = -1, code = 1;
    unsigned char raw_only[] = {TLSEXT_cert_type_rpk};
    if (!server || !client || SSL_CTX_set_min_proto_version(server, TLS1_3_VERSION) != 1 ||
        SSL_CTX_set_min_proto_version(client, TLS1_2_VERSION) != 1 ||
        SSL_CTX_set1_server_cert_type(server, raw_only, sizeof(raw_only)) != 1 ||
        SSL_CTX_use_PrivateKey_file(server, argv[1], SSL_FILETYPE_PEM) != 1 ||
        !backend_context(client, argv[2])) {
        fputs("TLS frontend configuration failed\n", stderr);
        goto done;
    }
    SSL_CTX_set_alpn_select_cb(server, select_h2, NULL);
    SSL_CTX_set_mode(server, SSL_MODE_ENABLE_PARTIAL_WRITE);
    SSL_CTX_set_mode(client, SSL_MODE_ENABLE_PARTIAL_WRITE);
    front = SSL_new(server);
    if (!front || !timeout_socket(STDIN_FILENO) || SSL_set_fd(front, STDIN_FILENO) != 1 ||
        SSL_accept(front) != 1 || !negotiated_h2(front)) {
        code = 0; /* Unsupported or unauthenticated handshakes are routine. */
        goto done;
    }

    backend = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {
        .sin_family = AF_INET, .sin_port = htons(19444)
    };
    back = SSL_new(client);
    if (backend < 0 || !back || !timeout_socket(backend) ||
        !local_backend(argv[3], &address) || connect(backend, (struct sockaddr *)&address, sizeof(address)) != 0 ||
        SSL_set_fd(back, backend) != 1 || SSL_connect(back) != 1 ||
        !negotiated_h2(back) || !nonblocking(STDIN_FILENO) || !nonblocking(backend)) {
        fputs("Local Relay connection failed\n", stderr);
        goto done;
    }

    code = relay(front, back);
done:
    SSL_free(front);
    SSL_free(back);
    SSL_CTX_free(server);
    SSL_CTX_free(client);
    if (backend >= 0)
        close(backend);
    return code;
}
