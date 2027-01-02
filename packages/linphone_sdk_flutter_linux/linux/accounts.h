#ifndef LINPHONE_SDK_FLUTTER_ACCOUNTS_H_
#define LINPHONE_SDK_FLUTTER_ACCOUNTS_H_

#include <linphone/core.h>

#include <algorithm>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <bctoolbox/list.h>
#include <bctoolbox/port.h>

// The SIP accounts of the Linux and Windows adapters. Keep both copies
// identical.
namespace linphone_sdk_flutter {

// SIP domains have no case; user names do.
inline bool SameDomain(std::string_view left, std::string_view right) {
  const auto lower = [](char c) {
    return c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c;
  };
  return std::equal(left.begin(), left.end(), right.begin(), right.end(),
                    [&](char a, char b) { return lower(a) == lower(b); });
}

// Whether two addresses name the same account: the same user and domain.
inline bool SameIdentity(const LinphoneAddress* left, const LinphoneAddress* right) {
  const char* left_user = linphone_address_get_username(left);
  const char* right_user = linphone_address_get_username(right);
  const char* left_domain = linphone_address_get_domain(left);
  const char* right_domain = linphone_address_get_domain(right);
  return left_user && right_user && left_domain && right_domain &&
         std::string_view(left_user) == right_user && SameDomain(left_domain, right_domain);
}

struct SipAccountEntry {
  std::string id;
  LinphoneAccount* account = nullptr;  // Owned reference.
  bool from_register = false;          // The account of register and unregister.
  // Set while unregistering: when to remove the account without an answer, in
  // microseconds of the adapter's monotonic clock.
  std::optional<int64_t> remove_at;
  // removeAccount ends with a last event, which the SDK has not reported yet.
  bool last_event_due = false;

  const LinphoneAddress* identity() const {
    return linphone_account_params_get_identity_address(linphone_account_get_params(account));
  }

  // The SIP address without password and parameters.
  std::string identity_uri() const {
    LinphoneAddress* clean = linphone_address_clone(identity());
    linphone_address_set_password(clean, nullptr);
    linphone_address_clean(clean);
    char* text = linphone_address_as_string_uri_only(clean);
    const std::string result(text ? text : "");
    if (text) bctbx_free(text);
    linphone_address_unref(clean);
    return result;
  }

  // Disables registration, which removes the binding at the server. SDK 5.5.49
  // sends nothing while a REGISTER is unanswered and does not try again, so
  // until the state is Ok this leaves the account as it is, to be called again.
  // Returns false when the SDK refuses.
  bool StopRegistering() const {
    const LinphoneAccountParams* current = linphone_account_get_params(account);
    if (linphone_account_get_state(account) != LinphoneRegistrationOk ||
        !linphone_account_params_register_enabled(current)) {
      return true;
    }
    LinphoneAccountParams* params = linphone_account_params_clone(current);
    if (!params) return false;
    linphone_account_params_enable_register(params, FALSE);
    const bool accepted = linphone_account_set_params(account, params) == 0;
    linphone_account_params_unref(params);
    return accepted;
  }
};

// Removes the credentials of one identity. The SDK keeps its own copy of an
// added credential, so only an entry of its list can be removed.
inline void RemoveCredentials(LinphoneCore* core, const LinphoneAddress* identity) {
  const char* user = linphone_address_get_username(identity);
  const char* domain = linphone_address_get_domain(identity);
  if (!user || !domain) return;
  std::vector<const LinphoneAuthInfo*> matches;
  for (const auto* node = linphone_core_get_auth_info_list(core); node; node = bctbx_list_next(node)) {
    const auto* auth = static_cast<const LinphoneAuthInfo*>(bctbx_list_get_data(node));
    const char* auth_user = linphone_auth_info_get_username(auth);
    const char* auth_domain = linphone_auth_info_get_domain(auth);
    if (auth_user && auth_domain && std::string_view(auth_user) == user &&
        SameDomain(auth_domain, domain)) {
      matches.push_back(auth);
    }
  }
  for (const auto* auth : matches) linphone_core_remove_auth_info(core, auth);
}

// How an account reaches its registrar, beyond the account parameters.
struct AccountRouting {
  // The first hop of REGISTER and calls. The SDK always sends a REGISTER to the
  // account's server address, whatever its routes say, and names the identity's
  // domain in it, so the proxy takes the registrar's place there.
  const LinphoneAddress* outbound_proxy = nullptr;
  std::vector<std::pair<std::string, std::string>> headers;  // In its REGISTER.
};

// In the order added. Pointers to entries are valid until the next change.
class SipAccounts {
 public:
  std::vector<SipAccountEntry> entries;

  template <typename Predicate>
  SipAccountEntry* FindIf(Predicate matches) {
    const auto found = std::find_if(entries.begin(), entries.end(), matches);
    return found == entries.end() ? nullptr : &*found;
  }
  SipAccountEntry* Find(std::string_view id) {
    return FindIf([&](const SipAccountEntry& entry) { return entry.id == id; });
  }
  SipAccountEntry* Find(const LinphoneAccount* account) {
    return FindIf([&](const SipAccountEntry& entry) { return entry.account == account; });
  }
  SipAccountEntry* Find(const LinphoneAddress* identity) {
    return FindIf([&](const SipAccountEntry& entry) {
      return SameIdentity(entry.identity(), identity);
    });
  }
  SipAccountEntry* Registered() {
    return FindIf([](const SipAccountEntry& entry) { return entry.from_register; });
  }

  // The account for a call without an accountId: the only one that is not being
  // removed. `several` is set when there is a choice to make.
  SipAccountEntry* Only(bool* several) {
    const auto staying = [](const SipAccountEntry& entry) { return !entry.remove_at; };
    *several = std::count_if(entries.begin(), entries.end(), staying) > 1;
    return *several ? nullptr : FindIf(staying);
  }

  // Adds a credential and an account for an identity that no entry has. The
  // username is the Digest login. An account without an outbound proxy that is
  // not from register sends its calls through its registrar. A failure leaves
  // nothing behind.
  bool Add(LinphoneCore* core, LinphoneAccountParams* params, const LinphoneAddress* identity,
           const char* username, const char* password, const std::string& id, bool from_register,
           const AccountRouting& routing = {}) {
    // The SDK finds credentials by the user and domain of the identity. The
    // optional user ID overrides the Digest login where it differs.
    const LinphoneAddress* route = routing.outbound_proxy;
    if (route && linphone_account_params_set_server_address(params, route) != 0) return false;
    if (!route && !from_register) route = linphone_account_params_get_server_address(params);
    if (route && !SetRoute(params, route)) return false;
    const char* user = linphone_address_get_username(identity);
    LinphoneAuthInfo* auth = linphone_factory_create_auth_info(
        linphone_factory_get(), user, std::string_view(user) == username ? nullptr : username,
        password, nullptr, nullptr, linphone_address_get_domain(identity));
    LinphoneAccount* account = linphone_core_create_account(core, params);
    if (!auth || !account) {
      if (auth) linphone_auth_info_unref(auth);
      if (account) linphone_account_unref(account);
      return false;
    }
    linphone_core_add_auth_info(core, auth);
    linphone_auth_info_unref(auth);
    // Before the SDK sends the first REGISTER.
    for (const auto& [name, value] : routing.headers) {
      linphone_account_add_custom_header(account, name.c_str(), value.c_str());
    }
    // Listed first: the SDK may report a state while it adds the account.
    entries.push_back({id, account, from_register, std::nullopt, false});
    if (linphone_core_add_account(core, account) != 0) {
      entries.pop_back();
      RemoveCredentials(core, identity);
      linphone_account_unref(account);
      return false;
    }
    EnsureDefault(core);
    return true;
  }

  void Remove(LinphoneCore* core, const LinphoneAccount* account) {
    SipAccountEntry* entry = Find(account);
    if (!entry) return;
    LinphoneAccount* removed = entry->account;
    LinphoneAddress* identity = linphone_address_clone(entry->identity());
    // Unlisted first, so that its remaining callbacks are ignored.
    entries.erase(entries.begin() + (entry - entries.data()));
    linphone_core_remove_account(core, removed);
    RemoveCredentials(core, identity);
    linphone_address_unref(identity);
    linphone_account_unref(removed);
    EnsureDefault(core);
  }

  // For a stopped Core, which drops its accounts and credentials itself.
  void Clear() {
    for (const auto& entry : entries) linphone_account_unref(entry.account);
    entries.clear();
  }

 private:
  // Without a route the SDK sends calls to other domains there directly.
  static bool SetRoute(LinphoneAccountParams* params, const LinphoneAddress* route) {
    bctbx_list_t* routes = bctbx_list_append(nullptr, const_cast<LinphoneAddress*>(route));
    const bool accepted = linphone_account_params_set_routes_addresses(params, routes) == 0;
    bctbx_list_free(routes);
    return accepted;
  }

  // SDK 5.5.49 crashes when it creates a conference without a default account.
  void EnsureDefault(LinphoneCore* core) {
    if (linphone_core_get_default_account(core) || entries.empty()) return;
    const SipAccountEntry* staying =
        FindIf([](const SipAccountEntry& entry) { return !entry.remove_at; });
    linphone_core_set_default_account(core, (staying ? staying : &entries.front())->account);
  }
};

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_ACCOUNTS_H_
