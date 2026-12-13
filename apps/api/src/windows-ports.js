// Only the installer-owned local port ranges are accepted.
export const validAppPort=value=>typeof value==='string'&&/^30[0-9]{2}$/.test(value);
export const validDbPort=value=>typeof value==='string'&&/^[0-9]{5}$/.test(value)&&Number(value)>=55432&&Number(value)<=55531;
export const validLocalOrigin=(origin,port)=>validAppPort(port)&&origin==='http://localhost:'+port;
