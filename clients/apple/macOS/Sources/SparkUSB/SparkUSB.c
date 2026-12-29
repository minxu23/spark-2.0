#include "SparkUSB.h"
#include <CoreFoundation/CFNumber.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>
#include <stdlib.h>
#include <string.h>

typedef IOUSBDeviceInterface500 **Device;
typedef IOUSBInterfaceInterface500 **Interface;
struct SparkPipe { Interface usb; UInt8 input, output; };

static uint32_t number(io_service_t service, CFStringRef key) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, NULL, 0);
    int32_t result = 0;
    if (value) {
        if (CFGetTypeID(value) == CFNumberGetTypeID())
            CFNumberGetValue(value, kCFNumberSInt32Type, &result);
        CFRelease(value);
    }
    return (uint32_t)result;
}

int spark_find_phone(SparkPhone *phone) {
    *phone = (SparkPhone){0};
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator)) return -1;
    int count = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        uint32_t vendor = number(service, CFSTR("idVendor")), product = number(service, CFSTR("idProduct"));
        int accessory = vendor == 0x18d1 && (product == 0x2d00 || product == 0x2d01);
        if (accessory || (vendor == 0x04e8 && product == 0x6860)) {
            count++;
            CFTypeRef name = IORegistryEntryCreateCFProperty(service, CFSTR("USB Product Name"), NULL, 0);
            if (name && CFEqual(name, CFSTR("SAMSUNG_Android"))) {
                phone->location = number(service, CFSTR("locationID"));
                phone->accessory = accessory;
                IORegistryEntryGetRegistryEntryID(service, &phone->entry);
            }
            if (name) CFRelease(name);
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return count == 1 && (!phone->entry || !phone->location) ? -1 : count;
}

static void *query(io_service_t service, CFUUIDRef type, CFUUIDRef iid) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    void *result = NULL;
    if (IOCreatePlugInInterfaceForService(service, type, kIOCFPlugInInterfaceID, &plugin, &score) == KERN_SUCCESS && plugin) {
        (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(iid), &result);
        (*plugin)->Release(plugin);
    }
    return result;
}

static Device getDevice(SparkPhone phone) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(phone.entry));
    if (!service) return NULL;
    Device dev = query(service, kIOUSBDeviceUserClientTypeID, kIOUSBDeviceInterfaceID500);
    IOObjectRelease(service);
    return dev;
}

static int control(Device dev, UInt8 request, UInt16 index, void *data, UInt16 size) {
    IOUSBDevRequestTO r = { .bmRequestType = request == 51 ? 0xc0 : 0x40, .bRequest = request,
        .wIndex = index, .wLength = size, .pData = data, .noDataTimeout = 1500, .completionTimeout = 1500 };
    return (*dev)->DeviceRequestTO(dev, &r) == kIOReturnSuccess && r.wLenDone == size;
}

int spark_switch_phone(SparkPhone phone) {
    if (phone.accessory) return 0;
    Device dev = getDevice(phone);
    if (!dev) return 0;
    UInt16 version = 0;
    int ok = control(dev, 51, 0, &version, sizeof(version)) && (version == 1 || version == 2);
    const char *strings[] = {"Spark", "Spark Personal", "Spark USB sync", "1"};
    for (int i = 0; ok && i < 4; i++)
        ok = control(dev, 52, i, (void *)strings[i], (UInt16)(strlen(strings[i]) + 1));
    if (ok) ok = control(dev, 53, 0, NULL, 0);
    (*dev)->Release(dev);
    return ok;
}

SparkPipe *spark_open_phone(SparkPhone phone) {
    if (!phone.accessory) return NULL;
    Device dev = getDevice(phone);
    if (!dev) return NULL;
    IOUSBFindInterfaceRequest match = { kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare,
        kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare };
    io_iterator_t iterator = 0;
    IOReturn status = (*dev)->CreateInterfaceIterator(dev, &match, &iterator);
    (*dev)->Release(dev);
    if (status) return NULL;
    io_service_t service;
    SparkPipe *pipe = NULL;
    while (!pipe && (service = IOIteratorNext(iterator))) {
        Interface usb = query(service, kIOUSBInterfaceUserClientTypeID, kIOUSBInterfaceInterfaceID500);
        IOObjectRelease(service);
        if (!usb) continue;
        UInt8 n = 0, index = 0;
        // Interface 1 may be ADB. Never claim it or seize a busy interface.
        if ((*usb)->GetInterfaceNumber(usb, &index) || index != 0 || (*usb)->GetNumEndpoints(usb, &n) ||
            n != 2 || (*usb)->USBInterfaceOpen(usb)) {
            (*usb)->Release(usb);
            continue;
        }
        SparkPipe found = { .usb = usb };
        for (UInt8 i = 1; i <= n; i++) {
            UInt8 direction, endpoint, type, interval;
            UInt16 size;
            if ((*usb)->GetPipeProperties(usb, i, &direction, &endpoint, &type, &size, &interval) || type != kUSBBulk) continue;
            if (direction == kUSBIn) found.input = i;
            if (direction == kUSBOut) found.output = i;
        }
        if (found.input && found.output) pipe = malloc(sizeof(*pipe));
        if (pipe) *pipe = found;
        else {
            (*usb)->USBInterfaceClose(usb);
            (*usb)->Release(usb);
        }
    }
    IOObjectRelease(iterator);
    return pipe;
}

int spark_read_phone(SparkPipe *pipe, uint8_t *bytes, uint32_t capacity, uint32_t timeout) {
    UInt32 size = capacity;
    IOReturn result = (*pipe->usb)->ReadPipeTO(pipe->usb, pipe->input, bytes, &size, timeout, timeout);
    if (result == kIOUSBTransactionTimeout || result == kIOReturnTimeout) return 0;
    return result == kIOReturnSuccess ? (int)size : -1;
}

int spark_write_phone(SparkPipe *pipe, const uint8_t *bytes, uint32_t count) {
    return (*pipe->usb)->WritePipeTO(pipe->usb, pipe->output, (void *)bytes, count, 3000, 3000) == kIOReturnSuccess;
}

void spark_close_phone(SparkPipe *pipe) {
    (*pipe->usb)->USBInterfaceClose(pipe->usb);
    (*pipe->usb)->Release(pipe->usb);
    free(pipe);
}
