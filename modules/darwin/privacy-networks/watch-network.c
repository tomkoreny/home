#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <Network/Network.h>
#include <dispatch/dispatch.h>
#include <stdbool.h>
#include <stdio.h>

// All callbacks run on the main queue. A newer path (including loss of
// connectivity) cancels any outstanding retries for the previous one.
static io_connect_t power;
static bool online;
static unsigned generation;

static void retryAfter(int seconds) {
    unsigned current = generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        if (current == generation) {
            puts("retry");
            fflush(stdout);
        }
    });
}

static void networkChanged(void) {
    ++generation;
    if (online) {
        // Coalesce route and DNS updates. A dial already in progress ignores
        // the first kick, so check once more after its five-second timeout.
        retryAfter(1);
        retryAfter(8);
    }
}

static void powerChanged(void *context, io_service_t service, natural_t message, void *argument) {
    switch (message) {
    case kIOMessageSystemWillSleep:
        ++generation;
        IOAllowPowerChange(power, (intptr_t)argument);
        break;
    case kIOMessageCanSystemSleep:
        IOAllowPowerChange(power, (intptr_t)argument);
        break;
    case kIOMessageSystemHasPoweredOn:
        // Waking on the same Wi-Fi need not change the default path.
        networkChanged();
        break;
    }
}

int main(void) {
    IONotificationPortRef port;
    io_object_t notifier;
    power = IORegisterForSystemPower(NULL, &port, powerChanged, &notifier);
    if (!power) {
        fputs("Cannot subscribe to system wake notifications\n", stderr);
        return 1;
    }
    IONotificationPortSetDispatchQueue(port, dispatch_get_main_queue());

    nw_path_monitor_t monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(monitor, dispatch_get_main_queue());
    nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
        online = nw_path_get_status(path) == nw_path_status_satisfied;
        networkChanged();
    });
    nw_path_monitor_start(monitor);
    dispatch_main();
}
