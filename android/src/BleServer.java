package local.netease.probe;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.content.Context;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.ParcelUuid;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import static android.bluetooth.BluetoothGatt.*;

/**
 * One subscribed central, one outstanding JSON request. All GATT state lives
 * on the I/O looper; media calls run on a separate serial worker.
 */
@SuppressLint("MissingPermission") // checked by the foreground service
public final class BleServer {
    public interface Listener {
        void status(String text);
        void disconnected();
        JSONObject request(BluetoothDevice peer, JSONObject json) throws Exception;
    }

    private static final UUID SERVICE = UUID.fromString("f79ab001-9f31-4834-ba1e-c81b04ec1a58");
    private static final UUID RX = UUID.fromString("f79ab002-9f31-4834-ba1e-c81b04ec1a58");
    private static final UUID TX = UUID.fromString("f79ab003-9f31-4834-ba1e-c81b04ec1a58");
    private static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private static final byte[] EMPTY = new byte[0];
    private static final int MAX_IN = 2048, MAX_OUT = 98304;
    private static final int FIRST = 1, LAST = 2;
    private final Context app;
    private final Listener listener;
    private final HandlerThread ioThread = new HandlerThread("Suisheng-BLE");
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Map<BluetoothDevice, Integer> sizes = new HashMap<>();
    private final ByteArrayOutputStream incoming = new ByteArrayOutputStream();
    private volatile boolean closed;
    private volatile long generation;
    private Handler io;
    private BluetoothGattServer server;
    private BluetoothGattCharacteristic tx;
    private BluetoothLeAdvertiser advertiser;
    private AdvertiseCallback advertising;
    private BluetoothDevice peer;
    private boolean published, working, inFlight;
    private int inputId, outputId, offset, lastId;
    private byte[] outgoing;
    private final Runnable partialTimeout = this::resetInput;
    private final Runnable timedOut = () -> drop(true);
    private final Runnable startupTimeout = () -> {
        if (!published) fail("蓝牙服务启动超时，请重新启动。");
    };

    public BleServer(Context context, Listener listener) {
        this.app = context.getApplicationContext();
        this.listener = listener;
    }

    public synchronized void start() {
        if (closed || io != null) return;
        ioThread.start();
        io = new Handler(ioThread.getLooper());
        post(this::open);
    }

    public void disconnect() {
        if (io != null) post(() -> drop(true));
    }

    public synchronized void close() {
        if (closed) return;
        closed = true;
        if (io == null) {
            worker.shutdownNow();
            return;
        }
        io.post(() -> {
            stopAdvertising();
            drop(true);
            if (server != null) {
                try { server.close(); } catch (RuntimeException ignored) {}
                server = null;
            }
            worker.shutdownNow();
            io.removeCallbacksAndMessages(null);
            ioThread.quitSafely();
        });
    }

    private void post(Runnable task) {
        if (!closed) io.post(() -> {
            if (closed) return;
            try { task.run(); }
            catch (SecurityException e) { fail("蓝牙授权已失效，请检查附近设备权限。"); }
            catch (RuntimeException e) { fail("蓝牙服务异常，请重新启动。"); }
        });
    }

    private void fail(String reason) {
        if (!closed) {
            listener.status(reason);
            close();
        }
    }

    private void open() {
        BluetoothManager manager = app.getSystemService(BluetoothManager.class);
        BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
        if (adapter == null || !adapter.isEnabled()) {
            fail("请开启手机蓝牙后重新启动。");
            return;
        }
        advertiser = adapter.getBluetoothLeAdvertiser();
        if (advertiser == null) {
            fail("手机未提供低功耗蓝牙广播，请检查蓝牙设置。");
            return;
        }
        server = manager.openGattServer(app, callbacks);
        if (server == null) {
            fail("无法注册蓝牙服务，请重启手机蓝牙。");
            return;
        }
        BluetoothGattService service = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        // The OS requires an encrypted link for every request, including the
        // initial authorization. Subscribe and service discovery reveal no media.
        BluetoothGattCharacteristic rx = new BluetoothGattCharacteristic(RX,
                BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE_ENCRYPTED);
        tx = new BluetoothGattCharacteristic(TX, BluetoothGattCharacteristic.PROPERTY_NOTIFY, 0);
        tx.addDescriptor(new BluetoothGattDescriptor(CCCD,
                BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE));
        service.addCharacteristic(rx);
        service.addCharacteristic(tx);
        if (!server.addService(service)) fail("系统拒绝注册蓝牙服务，请重新启动。");
        else io.postDelayed(startupTimeout, 10000);
    }

    private void advertise(boolean includeName) {
        if (closed || !published || peer != null || advertising != null) return;
        AdvertiseSettings settings = new AdvertiseSettings.Builder()
                .setConnectable(true).setTimeout(0)
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM).build();
        AdvertiseData beacon = new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(SERVICE)).build();
        AdvertiseData scan = includeName ? new AdvertiseData.Builder().setIncludeDeviceName(true).build() : null;
        advertising = new AdvertiseCallback() {
            @Override public void onStartSuccess(AdvertiseSettings settings) {
                post(() -> {
                    if (advertising == this && peer == null) listener.status("等待 Mac 连接");
                });
            }
            @Override public void onStartFailure(int error) {
                post(() -> {
                    if (advertising != this) return;
                    advertising = null;
                    if (includeName && error == ADVERTISE_FAILED_DATA_TOO_LARGE) advertise(false);
                    else fail("蓝牙广播启动失败（" + error + "），请重新启动。");
                });
            }
        };
        advertiser.startAdvertising(settings, beacon, scan, advertising);
    }

    private void stopAdvertising() {
        AdvertiseCallback old = advertising;
        advertising = null;
        if (old != null) {
            try { advertiser.stopAdvertising(old); } catch (RuntimeException ignored) {}
        }
    }

    private void watchdog(long millis) {
        io.removeCallbacks(timedOut);
        io.postDelayed(timedOut, millis);
    }

    private void resetInput() {
        io.removeCallbacks(partialTimeout);
        inputId = 0;
        incoming.reset();
    }

    private void drop(boolean cancelLink) {
        BluetoothDevice old = peer;
        if (old == null) return;
        peer = null;
        generation++;
        resetInput();
        io.removeCallbacks(timedOut);
        working = inFlight = false;
        outgoing = null;
        lastId = outputId = offset = 0;
        if (cancelLink) {
            try { server.cancelConnection(old); } catch (RuntimeException ignored) {}
        }
        listener.disconnected();
        if (!closed) post(() -> advertise(true));
    }

    private boolean ack(BluetoothDevice d, int id, int status, byte[] value) {
        if (server.sendResponse(d, id, status, 0, value)) return true;
        if (d.equals(peer)) drop(true);
        return false;
    }

    private static boolean isSubscription(BluetoothGattDescriptor desc) {
        return CCCD.equals(desc.getUuid()) && desc.getCharacteristic() != null
                && TX.equals(desc.getCharacteristic().getUuid());
    }

    private void subscribe(BluetoothDevice d, int id, BluetoothGattDescriptor desc,
                           boolean prepared, boolean respond, int off, byte[] value) {
        int code = GATT_SUCCESS;
        boolean enable = Arrays.equals(value, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
        if (prepared || !isSubscription(desc)) code = GATT_REQUEST_NOT_SUPPORTED;
        else if (off != 0) code = GATT_INVALID_OFFSET;
        else if (!enable && !Arrays.equals(value, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE))
            code = GATT_REQUEST_NOT_SUPPORTED;
        else if (peer != null && !d.equals(peer)) code = GATT_INSUFFICIENT_AUTHORIZATION;
        if (respond && !ack(d, id, code, EMPTY)) return;
        if (code != GATT_SUCCESS) return;
        if (enable && peer == null) {
            peer = d;
            generation++;
            stopAdvertising();
            watchdog(90000);
            listener.status("蓝牙已连接，等待加密请求");
        } else if (!enable && d.equals(peer)) {
            drop(false);
        }
    }

    // The I/O looper owns sizes. Both directions count the two header bytes.
    private int maxWrite() {
        return Math.min(180, sizes.getOrDefault(peer, 20));
    }

    /**
     * Wire format: one unsigned request ID, FIRST/LAST flags, payload bytes.
     * The 20-byte default works before MTU exchange and for older controllers.
     */
    private int frame(byte[] packet) {
        if (packet == null || packet.length < 3 || packet.length > maxWrite())
            return GATT_INVALID_ATTRIBUTE_LENGTH;
        int id = packet[0] & 255, flags = packet[1] & 255;
        if (id == 0 || (flags & ~(FIRST | LAST)) != 0 || id == lastId)
            return GATT_REQUEST_NOT_SUPPORTED;
        if (working || outgoing != null) return GATT_REQUEST_NOT_SUPPORTED;
        if ((flags & FIRST) != 0) {
            resetInput();
            inputId = id;
        }
        if (inputId != id) return GATT_REQUEST_NOT_SUPPORTED;
        if (incoming.size() + packet.length - 2 > MAX_IN)
            return GATT_INVALID_ATTRIBUTE_LENGTH;
        incoming.write(packet, 2, packet.length - 2);
        io.removeCallbacks(partialTimeout);
        io.postDelayed(partialTimeout, 6000);
        return GATT_SUCCESS;
    }

    private void receive(BluetoothDevice d, int requestId, BluetoothGattCharacteristic characteristic,
                         boolean prepared, boolean respond, int off, byte[] value) {
        if (!respond) return;
        if (!d.equals(peer) || !RX.equals(characteristic.getUuid()) || prepared || off != 0) {
            ack(d, requestId, GATT_REQUEST_NOT_SUPPORTED, EMPTY);
            return;
        }
        int code = frame(value);
        if (!ack(d, requestId, code, EMPTY)) return;
        if (code != GATT_SUCCESS) { resetInput(); return; }
        if ((value[1] & LAST) == 0) return;
        final byte[] bytes = incoming.toByteArray();
        final int id = inputId;
        final long session = generation;
        final int writeLimit = maxWrite();
        lastId = id;
        resetInput();
        working = true;
        if (!inFlight) watchdog(15000);
        worker.execute(() -> {
            if (closed || session != generation) return;
            byte[] result;
            try {
                String text = StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString();
                JSONObject request = new JSONObject(text);
                if (closed || session != generation) return;
                boolean hello = "hello".equals(request.optString("action"));
                JSONObject response = listener.request(d, request);
                if (hello && response.optBoolean("ready")) response.put("maxWrite", writeLimit);
                result = response.toString().getBytes(StandardCharsets.UTF_8);
                if (result.length > MAX_OUT) result = error("蓝牙响应太大。");
            } catch (Exception e) {
                result = error("请求未完成，请查看手机。");
            }
            final byte[] reply = result;
            post(() -> {
                if (session != generation || !working) return;
                working = false;
                outputId = id;
                outgoing = reply;
                offset = 0;
                sendNext();
            });
        });
    }

    private static byte[] error(String message) {
        return ("{\"error\":" + JSONObject.quote(message) + "}").getBytes(StandardCharsets.UTF_8);
    }

    @SuppressWarnings("deprecation")
    private void sendNext() {
        if (peer == null || outgoing == null || inFlight) return;
        int n = Math.min(outgoing.length - offset, sizes.getOrDefault(peer, 20) - 2);
        boolean last = offset + n == outgoing.length;
        byte[] packet = new byte[n + 2];
        packet[0] = (byte) outputId;
        packet[1] = (byte) ((offset == 0 ? FIRST : 0) | (last ? LAST : 0));
        System.arraycopy(outgoing, offset, packet, 2, n);
        offset += n;
        // The central may receive the final notification before the Android
        // callback. Allow the next request to queue, but never overlap sends.
        if (last) outgoing = null;
        boolean accepted;
        if (Build.VERSION.SDK_INT >= 33) {
            accepted = server.notifyCharacteristicChanged(peer, tx, false, packet) == BluetoothStatusCodes.SUCCESS;
        } else {
            accepted = tx.setValue(packet) && server.notifyCharacteristicChanged(peer, tx, false);
        }
        if (!accepted) { drop(true); return; }
        inFlight = true;
        watchdog(7000);
    }

    private final BluetoothGattServerCallback callbacks = new BluetoothGattServerCallback() {
        @Override public void onServiceAdded(int status, BluetoothGattService service) {
            post(() -> {
                if (status != GATT_SUCCESS || service == null || !SERVICE.equals(service.getUuid())) {
                    fail("系统未能发布蓝牙服务，请重试。");
                    return;
                }
                published = true;
                io.removeCallbacks(startupTimeout);
                advertise(true);
            });
        }

        @Override public void onConnectionStateChange(BluetoothDevice d, int status, int state) {
            post(() -> {
                // Android can surface other peripherals here. Only the central
                // subscribing to this exact service can claim the session.
                if (state == BluetoothProfile.STATE_DISCONNECTED || status != GATT_SUCCESS) {
                    sizes.remove(d);
                    if (d.equals(peer)) drop(false);
                }
            });
        }

        @Override public void onMtuChanged(BluetoothDevice d, int mtu) {
            post(() -> {
                if (sizes.size() < 32 || d.equals(peer) || sizes.containsKey(d))
                    sizes.put(d, Math.max(20, Math.min(512, mtu - 3)));
            });
        }

        @Override public void onDescriptorReadRequest(BluetoothDevice d, int id, int off,
                                                      BluetoothGattDescriptor descriptor) {
            post(() -> {
                if (!isSubscription(descriptor) || off != 0) {
                    ack(d, id, GATT_INVALID_OFFSET, EMPTY);
                    return;
                }
                ack(d, id, GATT_SUCCESS, d.equals(peer)
                        ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                        : BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE);
            });
        }

        @Override public void onDescriptorWriteRequest(BluetoothDevice d, int id,
                BluetoothGattDescriptor descriptor, boolean prepared, boolean respond, int off, byte[] value) {
            post(() -> subscribe(d, id, descriptor, prepared, respond, off, value));
        }

        @Override public void onCharacteristicWriteRequest(BluetoothDevice d, int id,
                BluetoothGattCharacteristic characteristic, boolean prepared, boolean respond, int off, byte[] value) {
            post(() -> receive(d, id, characteristic, prepared, respond, off, value));
        }

        @Override public void onCharacteristicReadRequest(BluetoothDevice d, int id, int off,
                                                          BluetoothGattCharacteristic characteristic) {
            post(() -> ack(d, id, GATT_READ_NOT_PERMITTED, EMPTY));
        }

        @Override public void onExecuteWrite(BluetoothDevice d, int requestId, boolean execute) {
            post(() -> ack(d, requestId, GATT_REQUEST_NOT_SUPPORTED, EMPTY));
        }

        @Override public void onNotificationSent(BluetoothDevice d, int status) {
            post(() -> {
                if (!d.equals(peer) || !inFlight) return;
                inFlight = false;
                if (status != GATT_SUCCESS) { drop(true); return; }
                if (outgoing != null) sendNext();
                else watchdog(working ? 15000 : 180000);
            });
        }
    };
}
