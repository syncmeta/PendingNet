"""Render Envoy's private bootstrap to stdout. Redirect to a mode 0600 file."""
import argparse
import json
import re
from pathlib import Path


def typed(kind, **options):
    return {"@type": "type.googleapis.com/envoy.extensions." + kind, **options}


def bootstrap(address, port, cert, key, users, traffic_log=None):
    if not isinstance(users, dict) or not users:
        raise ValueError("No relay credentials")
    cache = dict(name="relay_dns", dns_lookup_family="V4_ONLY")
    policies, routes = {}, []
    upgrades = [dict(upgrade_type=method, connect_config={}) for method in ("CONNECT", "CONNECT-UDP")]
    seen = set()
    for user, authorization in users.items():
        if not re.fullmatch(r"[a-zA-Z0-9_.-]{1,96}", user):
            raise ValueError("Invalid user ID")
        if (not isinstance(authorization, str) or not authorization.strip()
                or not authorization.isascii() or not authorization.isprintable() or authorization in seen):
            raise ValueError("Invalid or duplicate authorization header")
        seen.add(authorization)
        header = dict(name="authorization", string_match=dict(exact=authorization))
        policies[user] = dict(principals=[{"any": True}], permissions=[dict(header=header)])
        routes.append(dict(name=user, match=dict(connect_matcher={}, headers=[header]),
                           route=dict(cluster="relay", timeout="0s", upgrade_configs=upgrades)))
    filters = [
        dict(name="envoy.filters.http.rbac", typed_config=typed("filters.http.rbac.v3.RBAC",
             rules=dict(action="ALLOW", policies=policies))),
        dict(name="envoy.filters.http.dynamic_forward_proxy",
             typed_config=typed("filters.http.dynamic_forward_proxy.v3.FilterConfig", dns_cache_config=cache)),
        dict(name="envoy.filters.http.router", typed_config=typed("filters.http.router.v3.Router")),
    ]
    listeners = []
    for h3 in (True, False):
        alpn = "h3" if h3 else "h2"
        tls = dict(common_tls_context=dict(alpn_protocols=[alpn], tls_certificates=[
            dict(certificate_chain=dict(filename=cert), private_key=dict(filename=key))]))
        if h3:
            transport = dict(name="envoy.transport_sockets.quic", typed_config=typed(
                "transport_sockets.quic.v3.QuicDownstreamTransport", downstream_tls_context=tls))
            options = dict(http3_protocol_options=dict(allow_extended_connect=True))
        else:
            transport = dict(name="envoy.transport_sockets.tls", typed_config=typed(
                "transport_sockets.tls.v3.DownstreamTlsContext", **tls))
            options = dict(http2_protocol_options=dict(allow_connect=True))
        manager = typed("filters.network.http_connection_manager.v3.HttpConnectionManager",
                        codec_type="HTTP3" if h3 else "HTTP2", stat_prefix=alpn,
                        stream_idle_timeout="300s", http_filters=filters,
                        upgrade_configs=[dict(upgrade_type=x["upgrade_type"]) for x in upgrades],
                        route_config=dict(name="relay", virtual_hosts=[
                            dict(name="proxy", domains=["*"], routes=routes)]), **options)
        if traffic_log:
            # Completed tunnels only. Never log headers, address, host or path.
            manager["access_log"] = [dict(
                name="envoy.access_loggers.file",
                filter=dict(status_code_filter=dict(comparison=dict(op="EQ", value=dict(default_value=200)))),
                typed_config=typed("access_loggers.file.v3.FileAccessLog", path=traffic_log,
                                   log_format=dict(text_format="%ROUTE_NAME% %BYTES_RECEIVED% %BYTES_SENT%\n")))]
        listener = dict(name=alpn, address=dict(socket_address=dict(
            address=address, port_value=port, protocol="UDP" if h3 else "TCP")),
            filter_chains=[dict(transport_socket=transport, filters=[
                dict(name="envoy.filters.network.http_connection_manager", typed_config=manager)])])
        if h3:
            listener["udp_listener_config"] = dict(quic_options={})
        listeners.append(listener)
    cluster = dict(name="relay", connect_timeout="8s", lb_policy="CLUSTER_PROVIDED",
                   cluster_type=dict(name="envoy.clusters.dynamic_forward_proxy",
                                     typed_config=typed("clusters.dynamic_forward_proxy.v3.ClusterConfig",
                                                        dns_cache_config=cache)))
    return dict(static_resources=dict(listeners=listeners, clusters=[cluster]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--address", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=19444)
    parser.add_argument("--cert", required=True)
    parser.add_argument("--key", required=True)
    credentials = parser.add_mutually_exclusive_group(required=True)
    credentials.add_argument("--auth-file", type=Path)
    credentials.add_argument("--users-file", type=Path)
    parser.add_argument("--traffic-log")
    args = parser.parse_args()
    users = (json.loads(args.users_file.read_text()) if args.users_file
             else {"relay-shared": args.auth_file.read_text().strip()})
    print(json.dumps(bootstrap(args.address, args.port, args.cert, args.key, users, args.traffic_log)))
